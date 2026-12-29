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

static inline void event_closefd(poll_event_t *ev)
{
    switch (ev->filter) {
    case EVFILT_READ:
    case EVFILT_WRITE:
        // close duplicated fd
        if (EVENTFD(ev->reg_evt.data) != ev->ident) {
            close(EVENTFD(ev->reg_evt.data));
            ev->reg_evt.data.u64 = (uint32_t)-1;
        }
        break;

    case EVFILT_SIGNAL:
    case EVFILT_TIMER:
    case EVFILT_TRIGGER:
        // close signalfd, timerfd, or eventfd
        close(EVENTFD(ev->reg_evt.data));
        ev->reg_evt.data.u64 = (uint32_t)-1;
        break;
    }
}

// push the value at the index n of the uservalue of the event
void poll_event_getuv(lua_State *L, int ev_idx, int n)
{
    lua_getuservalue(L, ev_idx);
    lua_rawgeti(L, -1, n);
    lua_replace(L, -2);
}

static void set_udata(lua_State *L, int ev_idx, int udata_idx, int n)
{
    poll_event_t *ev = lua_touserdata(L, ev_idx);

    lua_getuservalue(L, ev_idx);
    lua_pushvalue(L, udata_idx);
    lua_rawseti(L, -2, n);
    if (lua_isnil(L, udata_idx)) {
        ev->has_udata &= ~(1 << n);
    } else {
        ev->has_udata |= 1 << n;
    }
    lua_pop(L, 1);
}

void poll_event_setudata(lua_State *L, int ev_idx, int udata_idx)
{
    set_udata(L, ev_idx, udata_idx, EVENT_UV_UDATA);
}

void poll_event_setwrudata(lua_State *L, int ev_idx, int udata_idx)
{
    set_udata(L, ev_idx, udata_idx, EVENT_UV_WRUDATA);
}

// push the user data of the side on which the event last occurred
void poll_event_pushudata(lua_State *L, poll_event_t *ev, int ev_idx)
{
    int n = (ev->filter == EVFILT_RDWR && ev->occ_side == EVFILT_WRITE) ?
                EVENT_UV_WRUDATA :
                EVENT_UV_UDATA;

    if (ev->has_udata & (1 << n)) {
        poll_event_getuv(L, ev_idx, n);
    } else {
        lua_pushnil(L);
    }
}

// uv_idx is the index of the uservalue of the poll instance
static void grow_slots(lua_State *L, poll_t *p, int uv_idx, int n)
{
    int size = p->nslot ? p->nslot : 32;

    if (n < p->nslot) {
        return;
    }
    while (size <= n) {
        size *= 2;
    }
    slot_t *slots = lua_newuserdata(L, sizeof(slot_t) * size);
    memset(slots, 0, sizeof(slot_t) * size);
    if (p->nslot) {
        memcpy(slots, p->slots, sizeof(slot_t) * p->nslot);
    }
    lua_rawseti(L, uv_idx, POLL_UV_SLOTS);
    p->slots = slots;
    p->nslot = size;
}

// the identifiers of the timers are arbitrary integers, so that the events that
// own them are managed with a hash table
static poll_event_t **timer_bucket(poll_event_t **timers, int nbucket,
                                   int ident)
{
    uint32_t h = (uint32_t)ident;
    return &timers[(h ^ (h >> 16)) & (uint32_t)(nbucket - 1)];
}

static void grow_timers(lua_State *L, poll_t *p, int uv_idx)
{
    int size = p->nbucket ? p->nbucket * 2 : 16;

    if (p->ntimer < p->nbucket) {
        return;
    }
    poll_event_t **timers = lua_newuserdata(L, sizeof(poll_event_t *) * size);
    memset(timers, 0, sizeof(poll_event_t *) * size);
    for (int i = 0; i < p->nbucket; i++) {
        poll_event_t *ev = p->timers[i];
        while (ev) {
            poll_event_t *next = ev->next;
            poll_event_t **b   = timer_bucket(timers, size, ev->ident);
            ev->next           = *b;
            *b                 = ev;
            ev                 = next;
        }
    }
    lua_rawseti(L, uv_idx, POLL_UV_TIMERS);
    p->timers  = timers;
    p->nbucket = size;
}

// allocate the memory required to own the identifier
static void reserve_ident(lua_State *L, poll_t *p, int uv_idx, int filter,
                          int ident)
{
    switch (filter) {
    case EVFILT_READ:
    case EVFILT_WRITE:
    case EVFILT_RDWR:
        grow_slots(L, p, uv_idx, ident);
        break;
    case EVFILT_TIMER:
        grow_timers(L, p, uv_idx);
        break;
    }
}

int poll_is_owned(poll_t *p, int filter, int ident)
{
    switch (filter) {
    case EVFILT_READ:
    case EVFILT_WRITE:
    case EVFILT_RDWR:
        return ident >= 0 && ident < p->nslot &&
               (p->slots[ident].owned & filter);
    case EVFILT_SIGNAL:
        return sigismember(&p->signals, ident) == 1;
    case EVFILT_TIMER:
        if (p->nbucket) {
            poll_event_t *ev = *timer_bucket(p->timers, p->nbucket, ident);
            while (ev && ev->ident != ident) {
                ev = ev->next;
            }
            return ev != NULL;
        }
    }
    // NOTE: the identifier of the trigger event is the eventfd created by it
    return 0;
}

// the event owns the pair of its type and identifier from the registration
// until it is reverted or collected, even while it is not watched
static void own_ident(poll_event_t *ev)
{
    poll_t *p = ev->p;

    switch (ev->filter) {
    case EVFILT_READ:
    case EVFILT_WRITE:
    case EVFILT_RDWR:
        p->slots[ev->ident].owned |= ev->filter;
        break;
    case EVFILT_SIGNAL:
        sigaddset(&p->signals, ev->ident);
        break;
    case EVFILT_TIMER: {
        poll_event_t **b = timer_bucket(p->timers, p->nbucket, ev->ident);
        ev->next         = *b;
        *b               = ev;
        p->ntimer++;
        break;
    }
    }
    ev->owned = 1;
}

static void disown_ident(poll_event_t *ev)
{
    poll_t *p = ev->p;

    if (!ev->owned) {
        return;
    }
    ev->owned = 0;
    switch (ev->filter) {
    case EVFILT_READ:
    case EVFILT_WRITE:
    case EVFILT_RDWR:
        p->slots[ev->ident].owned &= ~ev->filter;
        break;
    case EVFILT_SIGNAL:
        sigdelset(&p->signals, ev->ident);
        break;
    case EVFILT_TIMER: {
        poll_event_t **b = timer_bucket(p->timers, p->nbucket, ev->ident);
        while (*b != ev) {
            b = &(*b)->next;
        }
        *b       = ev->next;
        ev->next = NULL;
        p->ntimer--;
        break;
    }
    }
}

static void evset_del(lua_State *L, poll_event_t *ev, int uv_idx)
{
    int fd = EVENTFD(ev->reg_evt.data);

    ev->enabled         = 0;
    ev->p->slots[fd].ev = NULL;
    ev->p->nreg--;
    ev->p->nrdwr -= ev->filter == EVFILT_RDWR;
    lua_pushnil(L);
    lua_rawseti(L, uv_idx, fd);
}

int poll_event_gc_lua(lua_State *L)
{
    poll_event_t *ev = lua_touserdata(L, 1);

    lua_settop(L, 1);
    // NOTE: the watched event is collected together with the poll instance, and
    // they may still be used by the finalizers of other objects
    if (ev->enabled) {
        poll_event_getuv(L, 1, EVENT_UV_POLL);
        evset_del(L, ev, 2);
    }
    disown_ident(ev);
    event_closefd(ev);
    return 0;
}

int poll_event_tostring_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushfstring(L, "%s: %p", tname, ev);
    return 1;
}

static int renew_error(lua_State *L)
{
    lua_pushboolean(L, 0);
    lua_pushstring(L, strerror(errno));
    lua_pushinteger(L, errno);
    return 3;
}

int poll_event_renew_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    poll_t *p        = ev->p;
    int dupfd        = -1;

    if (lua_gettop(L) > 1) {
        p = luaL_checkudata(L, 2, POLL_MT);
    }

    if (ev->p != p) {
        lua_settop(L, 2);
        lua_getuservalue(L, 2);
        reserve_ident(L, p, 3, ev->filter, ev->ident);
    }

    // confirm that the new poll instance accepts the event before unwatching it
    if (ev->p != p && ev->owned) {
        int fd = EVENTFD(ev->reg_evt.data);

        if (poll_is_owned(p, ev->filter, ev->ident)) {
            errno = EEXIST;
            return renew_error(L);
        } else if (fd == ev->ident &&
                   ((ev->filter == EVFILT_READ &&
                     poll_is_owned(p, EVFILT_WRITE, ev->ident)) ||
                    (ev->filter == EVFILT_WRITE &&
                     poll_is_owned(p, EVFILT_READ, ev->ident)))) {
            // the opposite event may use the same fd
            dupfd = fcntl(fd, F_DUPFD_CLOEXEC, 0);
            if (dupfd == -1) {
                return renew_error(L);
            }
        }
    }

    int rc = poll_unwatch_event(L, 1);
    if (rc == POLL_ERROR) {
        int err = errno;
        if (dupfd != -1) {
            close(dupfd);
        }
        errno = err;
        return renew_error(L);
    }

    // replace poll instance
    if (ev->p != p) {
        int owned = ev->owned;

        disown_ident(ev);
        ev->p = p;
        lua_settop(L, 2);
        lua_getuservalue(L, 1);
        lua_getuservalue(L, 2);
        lua_rawseti(L, 3, EVENT_UV_POLL);
        if (dupfd != -1) {
            ev->reg_evt.data.u64 = dupfd;
        }
        if (owned) {
            own_ident(ev);
        }
    }

    // watch event again in new poll instance
    if (rc == POLL_OK) {
        return poll_event_watch_lua(L, tname);
    }

    lua_pushboolean(L, 1);
    return 1;
}

int poll_event_revert_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);

    if (poll_unwatch_event(L, 1) == POLL_ERROR) {
        // got error
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    disown_ident(ev);
    event_closefd(ev);
    ev->filter   = 0;
    ev->occ_side = 0;
    ev->reg_evt  = (event_t){0};
    ev->occ_evt  = (event_t){0};
    if (ev->has_udata) {
        lua_settop(L, 1);
        lua_pushnil(L);
        poll_event_setudata(L, 1, 2);
        if (ev->has_udata) {
            poll_event_setwrudata(L, 1, 2);
        }
    }
    lua_settop(L, 1);
    setupvaluemt(L);
    return 1;
}

poll_event_t *poll_evset_get(poll_t *p, event_t *evt)
{
    poll_event_t *ev = p->slots[EVENTFD(evt->data)].ev;

    // evt may belong to a previous registration of the same fd number
    return (ev && ev->reg_evt.data.u64 == evt->data.u64) ? ev : NULL;
}

// allocate the slot of the fd if the fd is valid
static int reserve_fd(lua_State *L, poll_t *p, int uv_idx, int fd)
{
    if (fd < 0) {
        errno = EBADF;
        return POLL_ERROR;
    } else if (fd >= p->nslot) {
        if (fcntl(fd, F_GETFD) == -1) {
            return POLL_ERROR;
        }
        grow_slots(L, p, uv_idx, fd);
    }
    return POLL_OK;
}

// call epoll_ctl with the registered event
static int ctl_event(poll_event_t *ev, int op)
{
    event_t evt = ev->reg_evt;

    if (ev->filter == EVFILT_RDWR) {
        // EPOLLONESHOT disables both sides when either of them occurs, so that
        // the occurred side is unwatched when it is consumed instead
        evt.events &= ~EV_ONESHOT;
    }
    return epoll_ctl(ev->p->fd, op, EVENTFD(evt.data), &evt);
}

static int watch_event(lua_State *L, int ev_idx, int uv_idx)
{
    poll_event_t *ev = lua_touserdata(L, ev_idx);
    poll_t *p        = ev->p;
    int fd           = EVENTFD(ev->reg_evt.data);

    if (ev->enabled) {
        // return error if already registered
        errno = EEXIST;
        return POLL_EALREADY;
    } else if (reserve_fd(L, p, uv_idx, fd) != POLL_OK) {
        return POLL_ERROR;
    } else if (p->slots[fd].ev) {
        return luaL_error(L, "[BUG] %s:%d: invalid implementation", __FILE__,
                          __LINE__);
    }

    // keep the event from being collected
    lua_pushvalue(L, ev_idx);
    lua_rawseti(L, uv_idx, fd);
    ev->enabled     = 1;
    p->slots[fd].ev = ev;
    p->nreg++;
    p->nrdwr += ev->filter == EVFILT_RDWR;

    // register event with a new identifier, because the events of the previous
    // registrations of the same fd number may still remain in the event list
    p->regid += REGID_INCR;
    ev->reg_evt.data.u64 = p->regid + (uint32_t)fd;
    if (ctl_event(ev, EPOLL_CTL_ADD) == -1) {
        evset_del(L, ev, uv_idx);
        return POLL_ERROR;
    }

    return POLL_OK;
}

int poll_watch_event(lua_State *L, int ev_idx)
{
    poll_event_getuv(L, ev_idx, EVENT_UV_POLL);
    int rc = watch_event(L, ev_idx, lua_gettop(L));
    lua_pop(L, 1);
    return rc;
}

// events to watch the sides of EVFILT_RDWR.
// NOTE: EPOLLRDHUP must be removed together with EPOLLIN, otherwise it is
// reported repeatedly after the peer has stopped sending
static uint32_t side_events(int sides)
{
    return ((sides & EVFILT_READ) ? EPOLLIN | EPOLLRDHUP : 0) |
           ((sides & EVFILT_WRITE) ? EPOLLOUT : 0);
}

int poll_register_event(lua_State *L, int uv_idx, int filter, int ident, int fd)
{
    poll_event_t *ev = lua_touserdata(L, 1);
    event_t reg_evt  = ev->reg_evt;

    if (reserve_fd(L, ev->p, uv_idx, fd) != POLL_OK) {
        return POLL_ERROR;
    }
    reserve_ident(L, ev->p, uv_idx, filter, ident);

    ev->ident  = ident;
    ev->filter = filter;
    ev->reg_evt.events |= (filter == EVFILT_WRITE) ? EPOLLOUT : EPOLLIN;
    if (filter == EVFILT_RDWR) {
        ev->reg_evt.events |= side_events(EVFILT_RDWR);
    } else if (ev->exclusive &&
               (filter == EVFILT_READ || filter == EVFILT_WRITE)) {
        ev->reg_evt.events |= EPOLLEXCLUSIVE;
    } else if (filter == EVFILT_READ) {
        // detect that the peer has stopped sending.
        // NOTE: it cannot be used with EPOLLEXCLUSIVE
        ev->reg_evt.events |= EPOLLRDHUP;
    }
    ev->reg_evt.data.u64 = fd;
    if (watch_event(L, 1, uv_idx) != POLL_OK) {
        // restore to the unregistered state
        ev->ident   = 0;
        ev->filter  = 0;
        ev->reg_evt = reg_evt;
        return POLL_ERROR;
    }
    own_ident(ev);

    return POLL_OK;
}

int poll_unwatch_event(lua_State *L, int ev_idx)
{
    poll_event_t *ev = lua_touserdata(L, ev_idx);

    if (!ev->enabled) {
        // not watched
        return POLL_EALREADY;
    }
    poll_event_getuv(L, ev_idx, EVENT_UV_POLL);
    int rc = poll_unwatch_event_at(L, ev, lua_gettop(L));
    lua_pop(L, 1);
    return rc;
}

int poll_unwatch_event_at(lua_State *L, poll_event_t *ev, int uv_idx)
{
    int errnum = 0;

    // unregister event
    if (epoll_ctl(ev->p->fd, EPOLL_CTL_DEL, EVENTFD(ev->reg_evt.data), NULL) ==
        -1) {
        switch (errno) {
        case EBADF:  // p->fd or the event fd is not a valid fd
        case ENOENT: // the event fd is not registered with this epoll instance
            break;

        case EPERM:  // the event fd is not supported by epoll
        case EINVAL: // p->fd is not an epoll fd
            // NOTE: probably, these errors are caused by bad implementation
            errnum = errno;
            break;

        default:
            return POLL_ERROR;
        }
    }
    evset_del(L, ev, uv_idx);

    if (errnum) {
        errno = errnum;
        return POLL_ERROR;
    }
    return POLL_OK;
}

int poll_watch_sides(lua_State *L, int ev_idx, int sides)
{
    poll_event_t *ev = lua_touserdata(L, ev_idx);
    event_t reg_evt  = ev->reg_evt;

    if (!ev->enabled) {
        ev->reg_evt.events &= ~side_events(EVFILT_RDWR);
        ev->reg_evt.events |= side_events(sides);
        return poll_watch_event(L, ev_idx);
    }

    ev->reg_evt.events |= side_events(sides);
    if (ev->reg_evt.events == reg_evt.events) {
        // already watched
        return POLL_EALREADY;
    }
    // use a new identifier to discard the events that occurred before the side
    // is watched. EPOLL_CTL_MOD reports the events that are still active again
    ev->p->regid += REGID_INCR;
    ev->reg_evt.data.u64 = ev->p->regid + (uint32_t)ev->ident;
    if (ctl_event(ev, EPOLL_CTL_MOD) == -1) {
        ev->reg_evt = reg_evt;
        return POLL_ERROR;
    }
    return POLL_OK;
}

int poll_unwatch_sides(lua_State *L, int ev_idx, int sides)
{
    poll_event_t *ev = lua_touserdata(L, ev_idx);

    if (!ev->enabled) {
        // not watched
        return POLL_EALREADY;
    }
    poll_event_getuv(L, ev_idx, EVENT_UV_POLL);
    int rc = poll_unwatch_sides_at(L, ev, lua_gettop(L), sides);
    lua_pop(L, 1);
    return rc;
}

int poll_unwatch_sides_at(lua_State *L, poll_event_t *ev, int uv_idx, int sides)
{
    event_t reg_evt = ev->reg_evt;

    ev->reg_evt.events &= ~side_events(sides);
    if (ev->reg_evt.events == reg_evt.events) {
        // not watched
        return POLL_EALREADY;
    } else if (!(ev->reg_evt.events & side_events(EVFILT_RDWR))) {
        // NOTE: EPOLLHUP and EPOLLERR are reported even if no side is watched,
        // so that the event must be removed
        ev->reg_evt = reg_evt;
        return poll_unwatch_event_at(L, ev, uv_idx);
    } else if (ctl_event(ev, EPOLL_CTL_MOD) == -1 && errno != EBADF &&
               errno != ENOENT) {
        ev->reg_evt = reg_evt;
        return POLL_ERROR;
    }
    return POLL_OK;
}

// push the result of watching or unwatching the event
int poll_event_watch_result(lua_State *L, int rc)
{
    switch (rc) {
    case POLL_OK:
        // success
        lua_pushboolean(L, 1);
        return 1;

    case POLL_EALREADY:
        // already watched or unwatched
        lua_pushboolean(L, 0);
        return 1;

    default:
        // got error
        lua_pushboolean(L, 0);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }
}

int poll_event_watch_lua(lua_State *L, const char *tname)
{
    luaL_checkudata(L, 1, tname);
    return poll_event_watch_result(L, poll_watch_event(L, 1));
}

int poll_event_unwatch_lua(lua_State *L, const char *tname)
{
    luaL_checkudata(L, 1, tname);
    return poll_event_watch_result(L, poll_unwatch_event(L, 1));
}

int poll_event_is_enabled_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushboolean(L, ev->enabled);
    return 1;
}

int poll_event_is_eof_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushboolean(L, ev->occ_evt.events & (EV_EOF | EV_ERROR));
    return 1;
}

int poll_event_is_readable_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushboolean(L, ev->occ_side == EVFILT_READ);
    return 1;
}

int poll_event_is_writable_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushboolean(L, ev->occ_side == EVFILT_WRITE);
    return 1;
}

int poll_event_is_level_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushboolean(L, !(ev->reg_evt.events & (EV_ONESHOT | EV_CLEAR)));
    return 1;
}

int poll_event_as_level_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);

    if (ev->enabled) {
        // event is in use
        errno = EINPROGRESS;
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    // treat event as level-triggered event
    ev->reg_evt.events &= ~(EV_ONESHOT | EV_CLEAR);
    lua_settop(L, 1);
    return 1;
}

int poll_event_is_edge_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushboolean(L, ev->reg_evt.events & EV_CLEAR);
    return 1;
}

int poll_event_as_edge_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);

    if (ev->enabled) {
        // event is in use
        errno = EINPROGRESS;
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    // treat event as edge-triggered event
    ev->reg_evt.events &= ~EV_ONESHOT;
    ev->reg_evt.events |= EV_CLEAR;
    lua_settop(L, 1);
    return 1;
}

int poll_event_is_oneshot_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushboolean(L, ev->reg_evt.events & EV_ONESHOT);
    return 1;
}

int poll_event_as_oneshot_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);

    if (ev->enabled || ev->exclusive) {
        // event is in use, or EPOLLEXCLUSIVE cannot be used with EPOLLONESHOT
        errno = ev->enabled ? EINPROGRESS : EINVAL;
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    // treat event as oneshot event
    ev->reg_evt.events &= ~EV_CLEAR;
    ev->reg_evt.events |= EV_ONESHOT;
    lua_settop(L, 1);
    return 1;
}

int poll_event_ident_lua(lua_State *L, const char *tname)
{
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    lua_pushinteger(L, ev->ident);
    return 1;
}

int poll_event_udata_lua(lua_State *L, const char *tname)
{
    int narg = lua_gettop(L);

    luaL_checkudata(L, 1, tname);
    poll_event_getuv(L, 1, EVENT_UV_UDATA);
    if (narg > 1) {
        // replace udata. it is released if nil
        poll_event_setudata(L, 1, 2);
    }

    return 1;
}

// evt is the registered or occurred event, and its user data must be placed at
// the top of the stack
static int push_event(lua_State *L, poll_event_t *ev, event_t evt)
{
    int edge    = evt.events & EV_CLEAR;
    int oneshot = evt.events & EV_ONESHOT;
    int eof     = evt.events & EV_EOF;

    // push event
    lua_createtable(L, 0, 5);
    lua_insert(L, -2);
    lua_setfield(L, -2, "udata");
    lua_pushinteger(L, ev->ident);
    lua_setfield(L, -2, "ident");
    if (edge) {
        lua_pushboolean(L, edge);
        lua_setfield(L, -2, "edge");
    }
    if (oneshot) {
        lua_pushboolean(L, oneshot);
        lua_setfield(L, -2, "oneshot");
    }
    if (eof) {
        lua_pushboolean(L, eof);
        lua_setfield(L, -2, "eof");
    }

    return 1;
}

int poll_event_getinfo_lua(lua_State *L, const char *tname)
{
    static const char *const opts[] = {
        "registered",
        "occurred",
        NULL,
    };
    poll_event_t *ev = luaL_checkudata(L, 1, tname);
    int selected     = luaL_checkoption(L, 2, NULL, opts);

    switch (selected) {
    case 0: {
        event_t evt = ev->reg_evt;
        // EPOLLRDHUP of the registered event does not mean that it occurred
        evt.events &= ~EV_EOF;
        poll_event_getuv(L, 1, EVENT_UV_UDATA);
        return push_event(L, ev, evt);
    }
    default:
        poll_event_pushudata(L, ev, 1);
        return push_event(L, ev, ev->occ_evt);
    }
}
