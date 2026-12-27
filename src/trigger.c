/**
 *  Copyright (C) 2026 Masatoshi Fukunaga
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
#include <sys/eventfd.h>

#define MODULE_MT POLL_TRIGGER_MT

int poll_trigger_new(lua_State *L)
{
    luaL_checkudata(L, 1, POLL_EVENT_MT);
    int semaphore = lua_toboolean(L, 2);
    int flags = EFD_CLOEXEC | EFD_NONBLOCK | (semaphore ? EFD_SEMAPHORE : 0);

    // keep udata reference (arg 3)
    if (!lua_isnoneornil(L, 3)) {
        poll_event_setudata(L, 1, 3);
    }

    int efd = eventfd(0, flags);
    if (efd == -1) {
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    // place the uservalue of the poll instance at the index 4
    lua_settop(L, 3);
    poll_event_getuv(L, 1, EVENT_UV_POLL);
    if (poll_register_event(L, 4, EVFILT_TRIGGER, efd, efd) != POLL_OK) {
        int err = errno;
        close(efd);
        errno = err;
        lua_pushnil(L);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    lua_settop(L, 1);
    setupvaluemt(L);
    return 1;
}

static int trigger_lua(lua_State *L)
{
    poll_event_t *ev = luaL_checkudata(L, 1, MODULE_MT);
    uint64_t val     = 1;

    if (!ev->enabled) {
        errno = EINPROGRESS;
        lua_pushboolean(L, 0);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    while (write(EVENTFD(ev->reg_evt.data), &val, sizeof(val)) == -1) {
        if (errno == EINTR) {
            continue;
        }
        lua_pushboolean(L, 0);
        lua_pushstring(L, strerror(errno));
        lua_pushinteger(L, errno);
        return 3;
    }

    lua_pushboolean(L, 1);
    return 1;
}

static int getinfo_lua(lua_State *L)
{
    return poll_event_getinfo_lua(L, MODULE_MT);
}

static int udata_lua(lua_State *L)
{
    return poll_event_udata_lua(L, MODULE_MT);
}

static int ident_lua(lua_State *L)
{
    return poll_event_ident_lua(L, MODULE_MT);
}

static int as_oneshot_lua(lua_State *L)
{
    return poll_event_as_oneshot_lua(L, MODULE_MT);
}

static int is_oneshot_lua(lua_State *L)
{
    return poll_event_is_oneshot_lua(L, MODULE_MT);
}

static int as_edge_lua(lua_State *L)
{
    return poll_event_as_edge_lua(L, MODULE_MT);
}

static int is_edge_lua(lua_State *L)
{
    return poll_event_is_edge_lua(L, MODULE_MT);
}

static int as_level_lua(lua_State *L)
{
    return poll_event_as_level_lua(L, MODULE_MT);
}

static int is_level_lua(lua_State *L)
{
    return poll_event_is_level_lua(L, MODULE_MT);
}

static int is_eof_lua(lua_State *L)
{
    return poll_event_is_eof_lua(L, MODULE_MT);
}

static int is_readable_lua(lua_State *L)
{
    return poll_event_is_readable_lua(L, MODULE_MT);
}

static int is_writable_lua(lua_State *L)
{
    return poll_event_is_writable_lua(L, MODULE_MT);
}

static int is_enabled_lua(lua_State *L)
{
    return poll_event_is_enabled_lua(L, MODULE_MT);
}

static int unwatch_lua(lua_State *L)
{
    return poll_event_unwatch_lua(L, MODULE_MT);
}

static int watch_lua(lua_State *L)
{
    return poll_event_watch_lua(L, MODULE_MT);
}

static int revert_lua(lua_State *L)
{
    return poll_event_revert_lua(L, MODULE_MT);
}

static int renew_lua(lua_State *L)
{
    return poll_event_renew_lua(L, MODULE_MT);
}

static int type_lua(lua_State *L)
{
    lua_pushliteral(L, "trigger");
    return 1;
}

static int tostring_lua(lua_State *L)
{
    return poll_event_tostring_lua(L, MODULE_MT);
}

static int gc_lua(lua_State *L)
{
    return poll_event_gc_lua(L);
}

void libopen_poll_trigger(lua_State *L)
{
    struct luaL_Reg mmethod[] = {
        {"__gc",       gc_lua      },
        {"__tostring", tostring_lua},
        {NULL,         NULL        }
    };
    struct luaL_Reg method[] = {
        {"type",        type_lua       },
        {"renew",       renew_lua      },
        {"watch",       watch_lua      },
        {"unwatch",     unwatch_lua    },
        {"trigger",     trigger_lua    },
        {"is_enabled",  is_enabled_lua },
        {"is_eof",      is_eof_lua     },
        {"is_readable", is_readable_lua},
        {"is_writable", is_writable_lua},
        {"is_level",    is_level_lua   },
        {"as_level",    as_level_lua   },
        {"is_edge",     is_edge_lua    },
        {"as_edge",     as_edge_lua    },
        {"is_oneshot",  is_oneshot_lua },
        {"as_oneshot",  as_oneshot_lua },
        {"ident",       ident_lua      },
        {"udata",       udata_lua      },
        {"getinfo",     getinfo_lua    },
        {NULL,          NULL           }
    };

    // create metatable
    luaL_newmetatable(L, MODULE_MT);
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
    // the event becomes epoll.event when it is reverted
    pushmtfunction(L, revert_lua, POLL_EVENT_MT);
    lua_setfield(L, -2, "revert");
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
}
