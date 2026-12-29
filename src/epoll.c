/**
 *  Copyright (C) 2023 Masatoshi Fukunaga
 *
 *  Permission is hereby granted, free of charge, to any person obtaining a
 *  copy of this software and associated documentation files (the "Software"),
 *  to deal in the Software without restriction, including without limitation
 *  the rights to use, copy, modify, merge, publish, distribute, sublicense,
 *  and/or sell copies of the Software, and to permit persons to whom the
 *  Software is furnished to do so, subject to the following conditions:
 *
 *  The above copyright notice and this permission notice shall be included in
 *  all copies or substantial portions of the Software.
 *
 *  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 *  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 *  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
 *  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 *  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 *  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 *  DEALINGS IN THE SOFTWARE.
 */

#include "lua_epoll.h"
#include <limits.h>
#include <sys/signalfd.h>
#include <time.h>

static int drain_event(poll_event_t *ev)
{
    union {
        struct signalfd_siginfo siginfo;
        uint64_t nexpires;
    } data;
    int size = sizeof(uint64_t);

    switch (ev->filter) {
    case EVFILT_SIGNAL:
        size = sizeof(struct signalfd_siginfo);
        /* fall through */
    case EVFILT_TIMER:
    case EVFILT_TRIGGER:
        if (read(EVENTFD(ev->reg_evt.data), (void *)&data, size) == -1) {
            // the data may have already been read by others: e.g. by another
            // poll instance that watches the same signal, or by another process
            // that shares the descriptor
            return (errno == EAGAIN) ? POLL_EDRAINED : POLL_ERROR;
        }
        break;
    }

    return POLL_OK;
}

// unwatch the side on which the event occurred
static int unwatch_occurred(lua_State *L, poll_event_t *ev, int uv_idx)
{
    if (ev->filter == EVFILT_RDWR) {
        return poll_unwatch_sides_at(L, ev, uv_idx, ev->occ_side);
    }
    return poll_unwatch_event_at(L, ev, uv_idx);
}

static int check_event_status(lua_State *L, poll_event_t *ev, int uv_idx)
{
    if (ev->occ_evt.events & (EV_EOF | EV_ERROR)) {
        // event should be disabled when error occurred or EV_EOF is set
        if (unwatch_occurred(L, ev, uv_idx) == POLL_ERROR) {
            return POLL_ERROR;
        }
        return EV_EOF;
    }

    int rc = drain_event(ev);
    if (ev->reg_evt.events & EV_ONESHOT) {
        if (rc == POLL_EDRAINED &&
            epoll_ctl(ev->p->fd, EPOLL_CTL_MOD, EVENTFD(ev->reg_evt.data),
                      &ev->reg_evt) == 0) {
            // the kernel disabled the event when it was reported, so that it
            // must be enabled again to wait for the next one
            return POLL_EDRAINED;
        }

        // oneshot event should be disabled
        int errnum = errno;
        if (unwatch_occurred(L, ev, uv_idx) == POLL_ERROR) {
            return POLL_ERROR;
        }
        errno = errnum;
        if (rc == POLL_OK) {
            return EV_ONESHOT;
        }
        return POLL_ERROR;
    }

    return rc;
}

// return the watched sides on which the EVFILT_RDWR event occurred
static int occurred_sides(poll_event_t *ev, uint32_t events)
{
    int sides = 0;

    // EPOLLHUP and EPOLLERR occur on both sides
    if ((ev->reg_evt.events & EPOLLIN) &&
        (events & (EPOLLIN | EV_EOF | EV_ERROR))) {
        sides |= EVFILT_READ;
    }
    if ((ev->reg_evt.events & EPOLLOUT) &&
        (events & (EPOLLOUT | EPOLLHUP | EV_ERROR))) {
        sides |= EVFILT_WRITE;
    }
    return sides;
}

// take out the next event that is still watched. the event that occurred on
// both sides is divided into the read side and the write side
static inline poll_event_t *next_event(poll_t *p)
{
    while (1) {
        event_t evt = {0};
        int sides   = EVFILT_RDWR;

        if (p->rest.events) {
            // the read side has already been taken out
            evt            = p->rest;
            p->rest.events = 0;
            sides          = EVFILT_WRITE;
        } else if (p->cur < p->nevt) {
            evt = p->evlist[p->cur++];
        } else {
            // free event list if all events are consumed
            p->cur  = 0;
            p->nevt = 0;
            return NULL;
        }

        poll_event_t *ev = poll_evset_get(p, &evt);
        if (!ev) {
            // event is already unwatched
            continue;
        }

        if (ev->filter != EVFILT_RDWR) {
            sides = (ev->filter == EVFILT_WRITE) ? EVFILT_WRITE : EVFILT_READ;
        } else {
            sides &= occurred_sides(ev, evt.events);
            if (!sides) {
                // the occurred side is already unwatched
                continue;
            } else if (sides == EVFILT_RDWR) {
                p->rest = evt;
                sides   = EVFILT_READ;
            }
            // remove the flags of the opposite side
            evt.events &= (sides == EVFILT_READ) ?
                              ~(uint32_t)EPOLLOUT :
                              ~(uint32_t)(EPOLLIN | EPOLLRDHUP);
        }
        ev->occ_evt  = evt;
        ev->occ_side = sides;
        return ev;
    }
}

static int consume_lua(lua_State *L)
{
    poll_t *p        = luaL_checkudata(L, 1, POLL_MT);
    poll_event_t *ev = NULL;

RECONSUME:
    lua_settop(L, 1);

    ev = next_event(p);
    if (!ev) {
        lua_pushnil(L);
        return 1;
    }

    // push the event and udata: [ep, ep_uv, ev, udata]
    lua_getuservalue(L, 1);
    lua_rawgeti(L, 2, EVENTFD(ev->occ_evt.data));
    poll_event_pushudata(L, ev, 3);

    // check event status
    switch (check_event_status(L, ev, 2)) {
    case POLL_OK:
        return 2;

    case POLL_EDRAINED:
        // event data has already been read by others
        goto RECONSUME;

    case EV_ONESHOT:
        lua_pushboolean(L, 1);
        return 3;
    case EV_EOF:
        lua_pushboolean(L, 1);
        lua_pushboolean(L, 1);
        return 4;

    default:
        lua_pushboolean(L, 1);
        lua_pushboolean(L, 1);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 6;
    }
}

static int cleanup_unconsumed_events(lua_State *L, int poll_idx)
{
    poll_t *p = lua_touserdata(L, poll_idx);

    if (p->rest.events || p->cur < p->nevt) {
        lua_getuservalue(L, poll_idx);
        int uv_idx       = lua_gettop(L);
        poll_event_t *ev = NULL;

        while ((ev = next_event(p))) {
            if (check_event_status(L, ev, uv_idx) == POLL_ERROR) {
                lua_pop(L, 1);
                return POLL_ERROR;
            }
        }
        lua_pop(L, 1);
    }

    return POLL_OK;
}

#if HAVE_EPOLL_PWAIT2
static int USE_PWAIT2 = 0;

static void check_pwait2(void)
{
    struct epoll_event evt = {0};
    struct timespec ts     = {0};

    // the running kernel may be older than the one of the build environment.
    // the invalid descriptor always causes an error, and it is ENOSYS only if
    // the kernel does not support epoll_pwait2.
    USE_PWAIT2 = epoll_pwait2(-1, &evt, 1, &ts, NULL) != -1 || errno != ENOSYS;
}
#endif

static int wait_events(poll_t *p, lua_Number sec)
{
#if HAVE_EPOLL_PWAIT2
    if (USE_PWAIT2) {
        struct timespec ts = {0};

        if (sec >= INT_MAX) {
            ts.tv_sec = INT_MAX;
        } else if (sec > 0) {
            ts.tv_sec  = (time_t)sec;
            ts.tv_nsec = (long)((sec - (lua_Number)ts.tv_sec) * 1000000000);
        }

        return epoll_pwait2(p->fd, p->evlist, p->nreg, (sec < 0) ? NULL : &ts,
                            NULL);
    }
#endif

    // NOTE: epoll_wait cannot wait for a fraction of a millisecond
    int msec = (sec < 0)                             ? -1 :
               (sec >= (lua_Number)(INT_MAX / 1000)) ? INT_MAX :
                                                       (int)(sec * 1000);
    return epoll_wait(p->fd, p->evlist, p->nreg, msec);
}

static int wait_lua(lua_State *L)
{
    poll_t *p      = luaL_checkudata(L, 1, POLL_MT);
    // default timeout: -1(never timeout)
    lua_Number sec = luaL_optnumber(L, 2, -1);

    if (p->fd == -1) {
        // already finalized
        errno = EBADF;
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    // cleanup current events
    if (cleanup_unconsumed_events(L, 1) == POLL_ERROR) {
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    if (p->nreg == 0) {
        // do not wait the event occurrs if no registered events exists
        lua_pushinteger(L, 0);
        return 1;
    }

    // grow event list
    if (p->evsize < p->nreg) {
        // double the size to avoid reallocating it on each registration
        int evsize = p->evsize ? p->evsize : 32;
        while (evsize < p->nreg) {
            evsize *= 2;
        }
        lua_getuservalue(L, 1);
        event_t *evlist = lua_newuserdata(L, sizeof(event_t) * evsize);
        lua_rawseti(L, -2, POLL_UV_EVLIST);
        p->evlist = evlist;
        p->evsize = evsize;
    }

    int nevt = wait_events(p, sec);

    // return number of event
    if (nevt != -1) {
        p->cur  = 0;
        p->nevt = nevt;
        if (p->nrdwr) {
            // the event that occurred on both sides is consumed twice
            for (int i = 0; i < p->nevt; i++) {
                poll_event_t *ev = poll_evset_get(p, &p->evlist[i]);
                if (ev && ev->filter == EVFILT_RDWR &&
                    occurred_sides(ev, p->evlist[i].events) == EVFILT_RDWR) {
                    nevt++;
                }
            }
        }
        lua_pushinteger(L, nevt);
        return 1;
    }

    // got error
    switch (errno) {
    // ignore error
    case ENOENT:
    case EINTR:
        errno = 0;
        lua_pushinteger(L, 0);
        return 1;

    // return error
    default:
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }
}

static int new_event_lua(lua_State *L)
{
    poll_t *p        = luaL_checkudata(L, 1, POLL_MT);
    int exclusive    = lua_toboolean(L, 2);
    poll_event_t *ev = lua_newuserdata(L, sizeof(poll_event_t));

    *ev = (poll_event_t){
        .p         = p,
        .exclusive = exclusive,
        .reg_evt   = (event_t){0},
        .occ_evt   = (event_t){0},
    };
    // create uservalue
    lua_createtable(L, 2, 0);
    lua_getuservalue(L, 1);
    lua_rawseti(L, -2, EVENT_UV_POLL);
    lua_setuservalue(L, -2);
    // set metatable
    setupvaluemt(L);

    return 1;
}

static int renew_lua(lua_State *L)
{
    poll_t *p = luaL_checkudata(L, 1, POLL_MT);

    if (p->fd == -1) {
        // already finalized. a new descriptor would never be closed
        errno = EBADF;
        lua_pushboolean(L, 0);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    // cleanup current events before renew
    if (cleanup_unconsumed_events(L, 1) != POLL_OK) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    int fd = poll_open();
    if (fd == -1) {
        // got error
        lua_pushboolean(L, 0);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    // NOTE: if the process is forked, the new fd may be the same as the old fd.
    if (fd != p->fd) {
        // close unused descriptor
        close(p->fd);
        p->fd = fd;
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int len_lua(lua_State *L)
{
    poll_t *p = luaL_checkudata(L, 1, POLL_MT);
    lua_pushinteger(L, p->nreg);
    return 1;
}

static int tostring_lua(lua_State *L)
{
    lua_pushfstring(L, POLL_MT ": %p", lua_touserdata(L, 1));
    return 1;
}

static int gc_lua(lua_State *L)
{
    poll_t *p = lua_touserdata(L, 1);

    // NOTE: this instance may still be used by the finalizers of other objects
    close(p->fd);
    p->fd = -1;

    return 0;
}

static int new_lua(lua_State *L)
{
    poll_t *p = lua_newuserdata(L, sizeof(poll_t));

    *p = (poll_t){
        // create poll descriptor
        .fd = poll_open(),
    };

    if (p->fd == -1) {
        // got error
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }
    sigemptyset(&p->signals);
    luaL_getmetatable(L, POLL_MT);
    lua_setmetatable(L, -2);

    // create uservalue
    lua_newtable(L);
    lua_pushvalue(L, -2);
    lua_rawseti(L, -2, POLL_UV_SELF);
    lua_setuservalue(L, -2);

    return 1;
}

static int usable_lua(lua_State *L)
{
    lua_pushboolean(L, 1);
    return 1;
}

LUALIB_API int luaopen_epoll(lua_State *L)
{
    struct luaL_Reg mmethod[] = {
        {"__gc",       gc_lua      },
        {"__tostring", tostring_lua},
        {"__len",      len_lua     },
        {NULL,         NULL        }
    };
    struct luaL_Reg method[] = {
        {"renew",   renew_lua  },
        {"wait",    wait_lua   },
        {"consume", consume_lua},
        {NULL,      NULL       }
    };

#if HAVE_EPOLL_PWAIT2
    check_pwait2();
#endif

    libopen_poll_event(L);
    libopen_poll_read(L);
    libopen_poll_write(L);
    libopen_poll_rdwr(L);
    libopen_poll_signal(L);
    libopen_poll_timer(L);
    libopen_poll_trigger(L);

    // create metatable
    luaL_newmetatable(L, POLL_MT);
    // metamethods
    for (struct luaL_Reg *ptr = mmethod; ptr->name; ptr++) {
        lua_pushcfunction(L, ptr->func);
        lua_setfield(L, -2, ptr->name);
    }
    // methods
    lua_newtable(L);
    for (struct luaL_Reg *ptr = method; ptr->name; ptr++) {
        lua_pushcfunction(L, ptr->func);
        lua_setfield(L, -2, ptr->name);
    }
    pushmtfunction(L, new_event_lua, POLL_EVENT_MT);
    lua_setfield(L, -2, "new_event");
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);

    // create table
    lua_newtable(L);
    lua_pushcfunction(L, new_lua);
    lua_setfield(L, -2, "new");
    lua_pushcfunction(L, usable_lua);
    lua_setfield(L, -2, "usable");

    return 1;
}
