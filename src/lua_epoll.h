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

#ifndef lua_epoll_h
#define lua_epoll_h

#include "config.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <string.h>
#include <sys/epoll.h>
#include <unistd.h>
// lualib
#include <lauxlib.h>

#if LUA_VERSION_NUM < 502
# define lua_getuservalue(L, idx) lua_getfenv(L, idx)
# define lua_setuservalue(L, idx) lua_setfenv(L, idx)
#endif

// push the function that has the metatable of tname as the first upvalue
static inline void pushmtfunction(lua_State *L, lua_CFunction fn,
                                  const char *tname)
{
    // NOTE: the metatable is created here if it is not opened yet
    luaL_newmetatable(L, tname);
    lua_pushcclosure(L, fn, 1);
}

// replace the metatable of the value at the top of the stack with the first
// upvalue of the running function
static inline void setupvaluemt(lua_State *L)
{
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_setmetatable(L, -2);
}

#if HAVE_EPOLL_CREATE1
# define poll_open() epoll_create1(EPOLL_CLOEXEC)
#else
# define poll_open() epoll_create(1)
#endif

#define EVFILT_READ    0x1
#define EVFILT_WRITE   0x2
#define EVFILT_RDWR    (EVFILT_READ | EVFILT_WRITE)
#define EVFILT_SIGNAL  0x4
#define EVFILT_TIMER   0x5
#define EVFILT_TRIGGER 0x6

// lua values and memory blocks are kept in the uservalue tables, so that the
// poll instance and its events are collected together even if they refer to
// each other. they are managed by poll_t and poll_event_t, and the tables are
// only used to keep them from being collected and to push them onto the stack.
//
// uservalue of the poll instance: the watched events are placed at the index of
// their fd, and the following values are placed at the negative indexes
#define POLL_UV_EVLIST   (-1) // memory block of poll_t.evlist
#define POLL_UV_SLOTS    (-2) // memory block of poll_t.slots
#define POLL_UV_TIMERS   (-3) // memory block of poll_t.timers
#define POLL_UV_SELF     (-4) // poll instance
// uservalue of the event: it refers to the uservalue of the poll instance
// instead of the poll instance, because that is what is needed to watch the
// event. POLL_UV_SELF keeps the poll instance as long as the event is alive
#define EVENT_UV_POLL    1 // uservalue of the poll instance
#define EVENT_UV_UDATA   2 // user data
#define EVENT_UV_WRUDATA 3 // user data of the write side of EVFILT_RDWR

#define EV_CLEAR   EPOLLET
#define EV_ONESHOT EPOLLONESHOT
#define EV_EOF     (EPOLLHUP | EPOLLRDHUP)
#define EV_ERROR   EPOLLERR

#ifndef EPOLLEXCLUSIVE
# define EPOLLEXCLUSIVE 0x0
#endif

typedef struct epoll_event event_t;

// data.u64 holds the registration identifier in the upper 32 bits and the fd in
// the lower 32 bits
#define REGID_INCR    ((uint64_t)1 << 32)
#define EVENTFD(data) ((int)((data).u64 & UINT32_MAX))

struct poll_event_st;

typedef struct {
    struct poll_event_st *ev; // watched event
    int owned; // EVFILT_READ and EVFILT_WRITE bits of the owners of the fd
} slot_t;

typedef struct {
    int fd;
    int nslot;                     // number of slots
    slot_t *slots;                 // indexed by fd
    int ntimer;                    // number of events in timers
    int nbucket;                   // number of buckets of timers
    struct poll_event_st **timers; // hash table of the events owning a timer
    sigset_t signals;              // signals owned by the events
    int nreg;
    int nrdwr; // number of EVFILT_RDWR events in nreg
    int nevt;
    int cur;
    int evsize;
    uint64_t regid; // identifier of the last registration (upper 32 bits)
    event_t *evlist;
    event_t rest; // write side of the consumed event. events is 0 if empty
} poll_t;

typedef struct poll_event_st {
    poll_t *p;
    struct poll_event_st *next; // next timer in the same bucket
    int has_udata;
    int exclusive; // watch the read and write events with EPOLLEXCLUSIVE
    int enabled;
    int owned; // owns the pair of filter and ident in the poll instance
    int ident;
    int filter;
    int occ_side;    // side of occ_evt: EVFILT_READ, EVFILT_WRITE or 0
    event_t reg_evt; // registered event
    event_t occ_evt; // occurred event
} poll_event_t;

#define POLL_MT         "epoll"
#define POLL_EVENT_MT   "epoll.event"
#define POLL_READ_MT    "epoll.read"
#define POLL_WRITE_MT   "epoll.write"
#define POLL_RDWR_MT    "epoll.rdwr"
#define POLL_SIGNAL_MT  "epoll.signal"
#define POLL_TIMER_MT   "epoll.timer"
#define POLL_TRIGGER_MT "epoll.trigger"

void libopen_poll_event(lua_State *L);
void libopen_poll_read(lua_State *L);
void libopen_poll_write(lua_State *L);
void libopen_poll_rdwr(lua_State *L);
void libopen_poll_signal(lua_State *L);
void libopen_poll_timer(lua_State *L);
void libopen_poll_trigger(lua_State *L);

int poll_raed_new(lua_State *L);
int poll_write_new(lua_State *L);
int poll_rdwr_new(lua_State *L);
int poll_signal_new(lua_State *L);
int poll_timer_new(lua_State *L);
int poll_trigger_new(lua_State *L);

int poll_event_gc_lua(lua_State *L);
int poll_event_tostring_lua(lua_State *L, const char *tname);
int poll_event_renew_lua(lua_State *L, const char *tname);
int poll_event_revert_lua(lua_State *L, const char *tname);

void poll_event_getuv(lua_State *L, int ev_idx, int n);
int poll_is_owned(poll_t *p, int filter, int ident);
poll_event_t *poll_evset_get(poll_t *p, event_t *evt);
void poll_event_setudata(lua_State *L, int ev_idx, int udata_idx);
void poll_event_setwrudata(lua_State *L, int ev_idx, int udata_idx);
void poll_event_pushudata(lua_State *L, poll_event_t *ev, int ev_idx);

#define POLL_ERROR    -1
#define POLL_OK       0
#define POLL_EALREADY 1
#define POLL_EDRAINED 2

int poll_watch_event(lua_State *L, int ev_idx);
int poll_unwatch_event(lua_State *L, int ev_idx);
int poll_unwatch_event_at(lua_State *L, poll_event_t *ev, int uv_idx);
int poll_watch_sides(lua_State *L, int ev_idx, int sides);
int poll_unwatch_sides(lua_State *L, int ev_idx, int sides);
int poll_unwatch_sides_at(lua_State *L, poll_event_t *ev, int uv_idx,
                          int sides);
int poll_register_event(lua_State *L, int uv_idx, int filter, int ident,
                        int fd);

int poll_event_watch_result(lua_State *L, int rc);
int poll_event_watch_lua(lua_State *L, const char *tname);
int poll_event_unwatch_lua(lua_State *L, const char *tname);

int poll_event_is_enabled_lua(lua_State *L, const char *tname);
int poll_event_is_eof_lua(lua_State *L, const char *tname);
int poll_event_is_readable_lua(lua_State *L, const char *tname);
int poll_event_is_writable_lua(lua_State *L, const char *tname);
int poll_event_is_level_lua(lua_State *L, const char *tname);
int poll_event_as_level_lua(lua_State *L, const char *tname);
int poll_event_is_edge_lua(lua_State *L, const char *tname);
int poll_event_as_edge_lua(lua_State *L, const char *tname);
int poll_event_is_oneshot_lua(lua_State *L, const char *tname);
int poll_event_as_oneshot_lua(lua_State *L, const char *tname);
int poll_event_ident_lua(lua_State *L, const char *tname);
int poll_event_udata_lua(lua_State *L, const char *tname);
int poll_event_getinfo_lua(lua_State *L, const char *tname);

#endif
