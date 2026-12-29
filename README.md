# lua-epoll

[![test](https://github.com/mah0x211/lua-epoll/actions/workflows/test.yml/badge.svg)](https://github.com/mah0x211/lua-epoll/actions/workflows/test.yml)
[![codecov](https://codecov.io/gh/mah0x211/lua-epoll/branch/master/graph/badge.svg)](https://codecov.io/gh/mah0x211/lua-epoll)

epoll bindings for lua


## Installation

```
luarocks install epoll
```


## ok = epoll.usable()

it returns `true` if the epoll is usable.

**Returns**

- `ok:boolean`: `true` on if the epoll is usable.


## ep, err, errno = epoll.new()

create a new epoll instance.

**Returns**

- `ep:epoll?`: epoll instance, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## Metamethods of epoll instance

### __len

return the number of registered events.

### __tostring

return the string representation of the epoll instance.

### __gc

close the epoll descriptor that holds by the epoll instance.
free the event-list that holds by the epoll instance.


## ok, err, errno = ep:renew()

disabled any events that have occurred and renew the file descriptor held by the epoll instance.

**NOTE:** this method should be called after forking the process. additionally, you need to invoke the `renew` method of the event instance that was created by the `epoll` instance.

**Returns**

- `ok:boolean`: `true` on success.
- `err:string`: error string.
- `errno:number`: error number.


## ev = ep:new_event( [exclusive] )

create a new `epoll.event` instance.

if multiple processes watch the same listening socket with their own epoll instances, all of them may be woken up for each connection. an exclusive event reduces these wake-ups by using the `EPOLLEXCLUSIVE` flag.

**NOTE:** the exclusive event cannot be changed to a one-shot event. it remains exclusive even after it is reverted.

**Parameters**

- `exclusive:boolean`: if `true`, the event is watched with the `EPOLLEXCLUSIVE` flag when it is registered with the `ev:as_read()` or `ev:as_write()` method. (default: `false`)

**Returns**

- `ev:epoll.event`: `epoll.event` instance.


## n, err, errno = ep:wait( [sec] )

wait for events. it consumes all remaining events before waiting for new events.

**NOTE:** if the `epoll_pwait2` function is not available (it requires Linux 5.11 or later and glibc 2.35 or later), the timeout is in milliseconds and its fraction is truncated. in this case, a timeout of less than 1 millisecond does not wait at all, so if you wait repeatedly until a deadline, adjust the remaining time to at least `0.001`.

**Parameters**

- `sec:number`: timeout in seconds. if the value is `nil` or `<0` then it waits forever.

**Returns**

- `n:number?`: the number of events, or `nil` if error occurred. an `epoll.rdwr` event that occurred on both the read and write sides is counted as two events.
- `err:string`: error string.
- `errno:number`: error number.

**Example**

```lua
local epoll = require('epoll')
local ep = assert(epoll.new())
-- register a new event for the file descriptor 0 (stdin)
local ev = assert(ep:new_event())
assert(ev:as_read(0))
-- wait until stdin is readable
local n, err, errno = ep:wait()
if err then
    print(err, errno)
    return
end
print('n:', n)
```


## ev, udata, disabled, eof, err, errno = ep:consume()

consume the occurred event.

**NOTE:** 

- if error occurred, the `udata` will be treated as the error message, and the `disabled` will be treated as error number.
- if it is a one-shot event, the event is automatically unwatched and `disabled` is set to `true`.
- if the event flag is set to `EPOLLHUP`, `EPOLLRDHUP` or `EPOLLERR`, the event is automatically unwatched, and the `disabled` and `eof` will be set to `true`.
- if the event has already been handled elsewhere after the `ep:wait()` method returned, it is skipped and remains watched. for example, a signal is taken by another epoll instance in the same process, or a timer is taken by another process that shares it after forking. therefore, the number of events that can be consumed may be less than the number returned by the `ep:wait()` method.
- if an `epoll.rdwr` event occurred on both sides, the read side is consumed first and the write side is consumed by the next call. the `udata`, `disabled` and `eof` are of the consumed side, and only that side is automatically unwatched. use the `ev:is_readable()` or `ev:is_writable()` method to get the consumed side.
- the automatically unwatched event still owns its identifier. call `ev:watch()` to watch it again, or `ev:revert()` to release the identifier.

**Returns**

- `ev:epoll.event?`: `epoll.event` instance, or `nil` if no event occurred.
- `udata:any`: userdata stored in the event.
- `disabled:boolean`: `true` if the event has been disabled.
- `eof:boolean`: `true` if the event flag is set to `EPOLLHUP`, `EPOLLRDHUP` or `EPOLLERR`.
- `err:string`: error message from `strerror(errno)`.
- `errno:number`: error number `errno`.

**Example**

```lua
local epoll = require('epoll')
local ep = assert(epoll.new())
-- register a new event for the file descriptor 0 (stdin)
local ev = assert(ep:new_event())
assert(ev:as_read(0, 'hello'))
-- wait until stdin is readable
local n, err, errno = ep:wait()
if err then
    print('error:', err, errno)
    return
end

print('n:', n)
-- consume the event
local occurred, udata, disabled, eof, err, errno = ep:consume()
if err then
    print('error:', err, errno)
elseif occurred then
    print('event occurred:', occurred, udata)
end
```


## `epoll.event` instance

`epoll.event` instance is used to register the following events.

- Read event: it watches the file descriptor until it becomes readable.
- Write event: it watches the file descriptor until it becomes writable.
- Read/Write event: it watches the file descriptor until it becomes readable or writable, with a single registration.
- Signal event: it watches the signal until it becomes occurred.
- Timer event: it watches the timer until it becomes expired.
- Trigger event: it fires a user-controlled wakeup on demand.

**NOTE:** a registered event owns the pair of its type and identifier in the epoll instance until it is reverted with the `ev:revert()` method, even while it is not watched. if the pair is owned by another event, the registration fails with `EEXIST`. an event that is garbage collected without being reverted also releases the pair.

- `epoll.read`: file descriptor used as the identifier.
- `epoll.write`: file descriptor used as the identifier.
- `epoll.rdwr`: file descriptor used as the identifier. it owns the identifier of both `epoll.read` and `epoll.write`.
- `epoll.signal`: signal number used as the identifier.
- `epoll.timer`: timer identifier used as the identifier.
- `epoll.trigger`: eventfd file descriptor used as the identifier.

### Closing the file descriptor

the file descriptor passed to the `ev:as_read()`, `ev:as_write()` or `ev:as_rdwr()` method is not closed by this module. before closing it, revert all events that use it with the `ev:revert()` method.

```lua
-- rev and wev are the read and write events of the same fd
assert(rev:revert())
assert(wev:revert())
-- then close the fd
```

the `ev:unwatch()` method is not enough, because it only pauses watching and the event keeps using the file descriptor. if the file descriptor is closed without reverting the events, the following problems occur.

- if both read and write events are registered for the same file descriptor, one of them internally uses a duplicate of it. since the duplicate remains open, the connection is not closed and the peer is not notified.
- the event still owns the identifier, so when a new file descriptor gets the same number, registering the same type of event for it fails with `EEXIST`.
- if the event is watched again after the number is reused, it watches the new file descriptor.

the same applies to an event that is automatically unwatched, such as a one-shot event.


## ok, err, errno = ev:renew( [ep] )

rewatch the event. if the `ep` is specified then it rewatch the event with the specified epoll instance.

**Parameters**

- `ep:epoll`: `epoll` instance.

**Returns**

- `ok:boolean`: `true` on success.
- `err:string`: error string.
- `errno:number`: error number.


## ok = ev:is_level()

return `true` if the event trigger is level trigger.

**Returns**

- `ok:boolean`: `true` if the event trigger is level trigger.


## ev, err, errno = ev:as_level()

change the event trigger to level trigger.

**NOTE:** the level trigger is a trigger that is activated while the state of the target is active.

**Returns**

- `ev:epoll.event?`: `epoll.event` instance on success, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## ok = ev:is_edge()

return `true` if the event trigger is edge trigger.

**Returns**

- `ok:boolean`: `true` if the event trigger is edge trigger.


## ev, err, errno = ev:as_edge()

change the event trigger to edge trigger.

**NOTE:** the edge trigger is a trigger that is activated only when the state of the target changes from inactive to active.

**Returns**

- `ev:epoll.event?`: `epoll.event` instance on success, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## ok = ev:is_oneshot()

return `true` if the event type is one-shot event.

**Returns**

- `ok:boolean`: `true` if the event type is one-shot event.


## ev, err, errno = ev:as_oneshot()

change the event type to one-shot event.

**NOTE:** the one-shot event is a event that is automatically unwatched after the event is activated. if the event is exclusive, it returns `EINVAL`.

**Returns**

- `ev:epoll.event?`: `epoll.event` instance on success, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## ev, err, errno = ev:as_read( fd [, udata] )

register a event that watches the file descriptor until it becomes readable.

this method is change the meta-table of the `ev` to `epoll.read`.

**NOTE:** when the peer stops sending, for example by closing the connection, the event occurs with `eof` and is automatically unwatched. an exclusive event does not detect it.

**Parameters**

- `fd:number`: file descriptor. the event must be reverted before closing it. see [Closing the file descriptor](#closing-the-file-descriptor).
- `udata:any`: user data.

**Returns**

- `ev:epoll.read?`: `epoll.read` instance that is changed the meta-table of the `ev`, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.

**Example**

```lua
local epoll = require('epoll')
local ep = assert(epoll.new())

-- register a new event for the file descriptor 0 (stdin)
local ev = assert(ep:new_event())
assert(ev:as_read(0, 'stdin is readable'))

-- wait until stdin is readable
local n, err, errno = ep:wait()
if err then
    print(err, errno)
    return
end
print('n:', n)

-- consume the event
while true do
    local occurred, udata, disabled, eof, err, errno = ep:consume()
    if err then
        print('error:', err, errno)
    elseif not occurred then
        break
    end
    print('event occurred:', occurred, udata)
end
```


## ev, err, errno = ev:as_write( fd [, udata] )

register a event that watches the file descriptor until it becomes writable.

this method is change the meta-table of the `ev` to `epoll.write`.

**Parameters**

- `fd:number`: file descriptor. the event must be reverted before closing it. see [Closing the file descriptor](#closing-the-file-descriptor).
- `udata:any`: user data.

**Returns**

- `ev:epoll.write?`: `epoll.write` instance that is changed the meta-table of the `ev`, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.

**Example**

```lua
local epoll = require('epoll')
local ep = assert(epoll.new())

-- register a new event for the file descriptor 1 (stdout)
local ev = assert(ep:new_event())
assert(ev:as_write(1, 'stdout is writable'))

-- wait until stdout is writable
local n, err, errno = ep:wait()
if err then
    print(err, errno)
    return
end
print('n:', n)

-- consume the event
while true do
    local occurred, udata, disabled, eof, err, errno = ep:consume()
    if err then
        print('error:', err, errno)
    elseif not occurred then
        break
    end
    print('event occurred:', occurred, udata)
end
```


## ev, err, errno = ev:as_rdwr( fd [, rdudata [, wrudata]] )

register a event that watches the file descriptor until it becomes readable or writable.

this method is change the meta-table of the `ev` to `epoll.rdwr`.

unlike registering both `ev:as_read()` and `ev:as_write()` for the same file descriptor, it uses a single registration without duplicating the file descriptor. on the other hand, the trigger is common to both sides. if you want to use a different trigger for each side, register them separately.

both sides are watched after the registration. use `ev:watch( side )` and `ev:unwatch( side )` to watch only the side you need.

**NOTE:**

- while the write side is watched and the file descriptor is writable, the write side of a level-triggered event always occurs. an edge-triggered event also occurs on the write side each time data is received. unwatch the write side while there is nothing to write.
- when the peer stops sending, the read side occurs with `eof` and only the read side is automatically unwatched. if the event flag is set to `EPOLLHUP` or `EPOLLERR`, each watched side occurs with `eof`.
- if it is a one-shot event, only the consumed side is automatically unwatched.
- if the event is exclusive, it returns `EINVAL`.

**Parameters**

- `fd:number`: file descriptor. the event must be reverted before closing it. see [Closing the file descriptor](#closing-the-file-descriptor).
- `rdudata:any`: user data of the read side.
- `wrudata:any`: user data of the write side. (default: `rdudata`)

**Returns**

- `ev:epoll.rdwr?`: `epoll.rdwr` instance that is changed the meta-table of the `ev`, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.

**Example**

```lua
local epoll = require('epoll')
local ep = assert(epoll.new())

-- register a new event for the connected socket descriptor
local ev = assert(ep:new_event())
assert(ev:as_rdwr(sockfd, 'socket is readable', 'socket is writable'))
-- watch only the read side until the send buffer becomes full
assert(ev:unwatch('write'))

-- watch the write side when the send operation returns EAGAIN
assert(ev:watch('write'))

-- wait until the socket is readable or writable
local n, err, errno = ep:wait()
if err then
    print(err, errno)
    return
end
print('n:', n)

-- consume the event
while true do
    local occurred, udata, disabled, eof, err, errno = ep:consume()
    if err then
        print('error:', err, errno)
    elseif not occurred then
        break
    end
    print('event occurred:', occurred, udata)
    if occurred:is_writable() and not disabled then
        assert(occurred:unwatch('write'))
    end
end
```


## ev, err, errno = ev:as_signal( signo [, udata] )

register a event that watches the signal until it becomes occurred.

this method is change the meta-table of the `ev` to `epoll.signal`.

**NOTE:** if multiple epoll instances in the same process watch the same signal, only one of them receives each signal.

**Parameters**

- `signo:number`: signal number.
- `udata:any`: user data.

**Returns**

- `ev:epoll.signal?`: `epoll.signal` instance that is changed the meta-table of the `ev`, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.

**Example**

```lua
local signal = require('signal')
local epoll = require('epoll')
local ep = assert(epoll.new())

-- register a new event for the signal SIGINT
local ev = assert(ep:new_event())
assert(ev:as_signal(signal.SIGINT, 'SIGINT occurred'))

-- wait until SIGINT is occurred
signal.block(signal.SIGINT)
local n, err, errno = ep:wait()
if err then
    print(err, errno)
    return
end
print('n:', n)

-- consume the event
while true do
    local occurred, udata, disabled, eof, err, errno = ep:consume()
    if err then
        print('error:', err, errno)
    elseif not occurred then
        break
    end
    print('event occurred:', occurred, udata)
end
```

## ev, err, errno = ev:as_timer( ident, sec [, udata] )

register a event that watches the timer until it becomes expired.

this method is change the meta-table of the `ev` to `epoll.timer`.

**Parameters**

- `ident:number`: timer identifier.
- `sec:number`: timer interval in seconds.
- `udata:any`: user data.

**Returns**

- `ev:epoll.timer?`: `epoll.timer` instance that is changed the meta-table of the `ev`, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.

**Example**

```lua
local epoll = require('epoll')
local ep = assert(epoll.new())

-- register a new event for the timer
local ev = assert(ep:new_event())
assert(ev:as_timer(123, 0.150, 'timer expired after 150 milliseconds'))

-- wait until the timer is expired
local n, err, errno = ep:wait()
if err then
    print(err, errno)
    return
end
print('n:', n)

-- consume the event
while true do
    local occurred, udata, disabled, eof, err, errno = ep:consume()
    if err then
        print('error:', err, errno)
    elseif not occurred then
        break
    end
    print('event occurred:', occurred, udata)
end
```


## ev, err, errno = ev:as_trigger( [semaphore [, udata]] )

register a trigger event that fires on demand by calling `ev:trigger()`.

this method changes the meta-table of the `ev` to `epoll.trigger`.

**Parameters**

- `semaphore:boolean`: if `true`, use semaphore mode where each `trigger()` call fires one independent wake-up. if `false` (default), counter mode coalesces multiple `trigger()` calls into a single wake-up.
- `udata:any`: user data.

**Returns**

- `ev:epoll.trigger?`: `epoll.trigger` instance, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.

**Example**

```lua
local epoll = require('epoll')
local ep = assert(epoll.new())

-- register a trigger event
local ev = assert(ep:new_event())
assert(ev:as_trigger(false, 'trigger context'))

-- fire the trigger from anywhere (e.g. another coroutine)
assert(ev:trigger())

-- wait for the event
local n, err, errno = ep:wait(1.0)
if err then
    print(err, errno)
    return
end
print('n:', n)

-- consume the event
while true do
    local occurred, udata, disabled, eof, err, errno = ep:consume()
    if err then
        print('error:', err, errno)
    elseif not occurred then
        break
    end
    print('event occurred:', occurred, udata)
end
```


## ok, err, errno = ev:trigger()

fire the trigger event to wake up a waiting `ep:wait()` call.

**NOTE:** returns an error if the event is not currently watched (disabled).

**Returns**

- `ok:boolean`: `true` on success.
- `err:string`: error string.
- `errno:number`: error number.


## Common Methods

the following methods are common methods of the `epoll.read`, `epoll.write`, `epoll.rdwr`, `epoll.signal`, `epoll.timer` and `epoll.trigger` instances.

## t = ev:type()

return the event type.

**Returns**

- `t:string`: event type as follows.
  - `event`: type of the `epoll.event` instance.
  - `read`: type of the `epoll.read` instance.
  - `write`: type of the `epoll.write` instance.
  - `rdwr`: type of the `epoll.rdwr` instance.
  - `signal`: type of the `epoll.signal` instance.
  - `timer`: type of the `epoll.timer` instance.
  - `trigger`: type of the `epoll.trigger` instance.


## ok, err, errno = ev:renew( [ep] )

rewatch the event. if the `ep` is specified then it rewatch the event with the specified epoll instance.

**NOTE:** if the pair of the type and identifier is owned by another event in the specified epoll instance, it returns `false` with `EEXIST` and the event remains in the current epoll instance.

**Parameters**

- `ep:epoll`: `epoll` instance.

**Returns**

- `ok:boolean`: `true` on success.
- `err:string`: error string.
- `errno:number`: error number.


## ev, err, errno = ev:revert()

revert the event to the `epoll.event` instance. if the event is enabled then it disable the event.

**NOTE:** the pair of the type and identifier is released, so that it can be registered with another event. this method must be called before closing the file descriptor used by the event. see [Closing the file descriptor](#closing-the-file-descriptor).

**Returns**

- `ev:epoll.event?`: `epoll.event` instance that is reverted the meta-table of the `ev`, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## ok, err, errno = ev:watch( [side] )

watch the event.

**NOTE:** if the event is already watched, then the method will return `false`. the file descriptor used by the event must be open.

**Parameters**

- `side:string`: side of the `epoll.rdwr` event to watch, `read` or `write`. if it is not specified, both sides are watched. the other events ignore it.

**Returns**

- `ok:boolean`: `true` on success.
- `err:string`: error string.
- `errno:number`: error number.


## ok, err, errno = ev:unwatch( [side] )

unwatch the event.

**NOTE:** if the event is enabled then it disable the event. the event still owns the pair of its type and identifier, so it can be watched again with the `ev:watch()` method. use the `ev:revert()` method to release the pair, or before closing the file descriptor used by the event.

**Parameters**

- `side:string`: side of the `epoll.rdwr` event to unwatch, `read` or `write`. if it is not specified, both sides are unwatched. the other events ignore it.

**Returns**

- `ok:boolean`: `true` on success.
- `err:string`: error string.
- `errno:number`: error number.


## ok = ev:is_enabled()

return `true` if the event is enabled (watching).

**Returns**

- `ok:boolean`: `true` if the event is enabled (watching). the `epoll.rdwr` event is enabled while at least one side is watched.


## ok = ev:is_eof()

return `true` if the event is occurred with `EPOLLHUP`, `EPOLLRDHUP` or `EPOLLERR` flag.

**Returns**

- `ok:boolean`: `true` if the event is occurred with `EPOLLHUP`, `EPOLLRDHUP` or `EPOLLERR` flag.


## ok = ev:is_readable()

return `true` if the last occurred event is of the read side.

**NOTE:** it only indicates the side of the event, so it also returns `true` if the event is occurred with an error or `eof`. the `epoll.signal`, `epoll.timer` and `epoll.trigger` events occur on the read side.

**Returns**

- `ok:boolean`: `true` if the last occurred event is of the read side. `false` if it is of the write side, or if the event has not occurred yet.


## ok = ev:is_writable()

return `true` if the last occurred event is of the write side.

**NOTE:** it only indicates the side of the event, so it also returns `true` if the event is occurred with an error or `eof`.

**Returns**

- `ok:boolean`: `true` if the last occurred event is of the write side. `false` if it is of the read side, or if the event has not occurred yet.


## ok = ev:is_level()

return `true` if the event trigger is level trigger.

**Returns**

- `ok:boolean`: `true` if the event trigger is level trigger.


## ev, err, errno = ev:as_level()

change the event trigger to level trigger.

**NOTE:** if the event is enabled, it can not be changed.

**Returns**

- `ev:epoll.event?`: the event instance on success, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## ok = ev:is_edge()

return `true` if the event trigger is edge trigger.

**Returns**

- `ok:boolean`: `true` if the event trigger is edge trigger.


## ev, err, errno = ev:as_edge()

change the event trigger to edge trigger.

**NOTE:** if the event is enabled, it can not be changed.

**Returns**

- `ev:epoll.event?`: the event instance on success, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## ok = ev:is_oneshot()

return `true` if the event type is one-shot event.

**Returns**

- `ok:boolean`: `true` if the event type is one-shot event.


## ev, err, errno = ev:as_oneshot()

change the event type to one-shot event.

**NOTE:** if the event is enabled, it can not be changed.

**Returns**

- `ev:epoll.event?`: the event instance on success, or `nil` if error occurred.
- `err:string`: error string.
- `errno:number`: error number.


## ident = ev:ident()

return the identifier of the event.

**Returns**

- `ident:number`: identifier of the event.


## udata, wrudata = ev:udata( [udata [, side]] )

set or return the user data of the event. 

if the `udata` is specified then it set the user data of the event and return the previous user data.

**Parameters**

- `udata:any`: user data. if it is `nil`, the user data is removed.
- `side:string`: side of the `epoll.rdwr` event to set the user data, `read` or `write`. if it is not specified, the user data of both sides are set. the other events ignore it.

**Returns**

- `udata:any`: user data of the event. if the `side` is specified, it is the user data of that side.
- `wrudata:any`: user data of the write side. it is returned only by the `epoll.rdwr` event if the `side` is not specified.


## info = ev:getinfo( event )

get the information of the specified event.

**Parameters**

- `event:string`: event name as follows.
  - `registered`: return the information of the event that is registered.
  - `occurred`: return the information of the event that is occurred.
  
**Returns**

- `info:table`: information of the event.
  - `ident:number`: identifier of the event.
  - `udata:any`: user data of the event. for the `epoll.rdwr` event, it is the user data of the occurred side if `occurred` is specified, otherwise the user data of the read side.
  - `edge:boolean`: `true` if the event trigger is edge trigger.
  - `oneshot:boolean`: `true` if the event type is one-shot event.
  - `eof:boolean`: `true` if the event was closed or errored (`EPOLLHUP`, `EPOLLRDHUP` or `EPOLLERR`). only present when set.

