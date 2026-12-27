local testcase = require('testcase')
local fork = require('testcase.fork')
local assert = require('assert')
local epoll = require('epoll')
local errno = require('errno')

function testcase.type()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())

    -- test that get the event type
    assert.equal(ev:type(), 'trigger')
end

function testcase.renew()
    local ep1 = assert(epoll.new())
    local ep2 = assert(epoll.new())
    local ev = ep1:new_event()
    assert(ev:as_trigger())

    -- test that renew event with other epoll
    assert(ev:renew(ep2))

    -- test that throws an error if invalid argument
    local err = assert.throws(function()
        ev:renew('invalid')
    end)
    assert.match(err, 'epoll expected')
end

function testcase.revert()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())
    assert.match(ev, '^epoll%.trigger: ', false)

    -- test that revert event to initial state
    assert(ev:revert())
    assert.match(ev, '^epoll%.event: ', false)
end

function testcase.watch_unwatch()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())

    -- test that return false without error if event is already watched
    local ok, err, errnum = ev:watch()
    assert.is_false(ok)
    assert.is_nil(err)
    assert.is_nil(errnum)

    -- test that return true if event is unwatched
    ok, err, errnum = ev:unwatch()
    assert.is_true(ok)
    assert.is_nil(err)
    assert.is_nil(errnum)

    -- test that return false without error if event is already unwatched
    ok, err, errnum = ev:unwatch()
    assert.is_false(ok)
    assert.is_nil(err)
    assert.is_nil(errnum)

    -- test that return true if event will be re-watched
    ok, err, errnum = ev:watch()
    assert.is_true(ok)
    assert.is_nil(err)
    assert.is_nil(errnum)
end

function testcase.is_enabled()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())

    -- test that return true if event is enabled
    assert.is_true(ev:is_enabled())

    -- test that return false if event is not enabled
    assert(ev:unwatch())
    assert.is_false(ev:is_enabled())
end

function testcase.as_level_is_level()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())
    ev:unwatch()

    -- test that remove the oneshot flags
    assert(ev:as_oneshot())
    assert.is_false(ev:is_level())
    assert(ev:as_level())
    assert.is_true(ev:is_level())

    -- test that remove the edge flag
    assert(ev:as_edge())
    assert.is_false(ev:is_level())
    assert(ev:as_level())
    assert.is_true(ev:is_level())

    -- test that return error if event is in-progress
    assert(ev:watch())
    local err, errnum
    ev, err, errnum = ev:as_level()
    assert.is_nil(ev)
    assert.equal(err, errno.EINPROGRESS.message)
    assert.equal(errnum, errno.EINPROGRESS.code)
end

function testcase.as_edge_is_edge()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())
    ev:unwatch()

    -- test that set the edge flags
    assert.is_false(ev:is_edge())
    assert(ev:as_edge())
    assert.is_true(ev:is_edge())

    -- test that return error if event is in-progress
    assert(ev:watch())
    local err, errnum
    ev, err, errnum = ev:as_edge()
    assert.is_nil(ev)
    assert.equal(err, errno.EINPROGRESS.message)
    assert.equal(errnum, errno.EINPROGRESS.code)
end

function testcase.as_oneshot_is_oneshot()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())
    ev:unwatch()

    -- test that set the oneshot flags
    assert.is_false(ev:is_oneshot())
    assert(ev:as_oneshot())
    assert.is_true(ev:is_oneshot())

    -- test that return error if event is in-progress
    assert(ev:watch())
    local err, errnum
    ev, err, errnum = ev:as_oneshot()
    assert.is_nil(ev)
    assert.equal(err, errno.EINPROGRESS.message)
    assert.equal(errnum, errno.EINPROGRESS.code)
end

function testcase.ident()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())

    -- test that return ident (eventfd, a non-negative integer)
    local id = ev:ident()
    assert.is_int(id)
    assert(id >= 0)
end

function testcase.udata()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger(false, 'mydata'))

    -- test that set udata to nil and return previous udata
    assert.equal(ev:udata(nil), 'mydata')

    -- test that return nil
    assert.is_nil(ev:udata())
end

function testcase.getinfo()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())

    -- test that get info of registered event
    assert.is_table(ev:getinfo('registered'))

    -- test that get info of occurred event
    assert.is_table(ev:getinfo('occurred'))

    -- test that throws an error if invalid info name
    local err = assert.throws(function()
        ev:getinfo('invalid')
    end)
    assert.match(err, 'invalid option')
end

function testcase.event_type_is_kept_by_as_trigger()
    local ep = assert(epoll.new())

    -- test that the event is unwatched after it is consumed
    local ev = ep:new_event()
    assert(ev:as_oneshot())
    assert(ev:as_trigger())
    assert.is_true(ev:is_oneshot())
    assert(ev:trigger())
    assert.equal(assert(ep:wait(1)), 1)
    local oev, _, disabled = ep:consume()
    assert.equal(oev, ev)
    assert.is_true(disabled)
    assert.is_false(ev:is_enabled())

    -- test that the event remains edge-triggered
    ev = ep:new_event()
    assert(ev:as_edge())
    assert(ev:as_trigger())
    assert.is_true(ev:is_edge())
    for _ = 1, 2 do
        assert(ev:trigger())
        assert.equal(assert(ep:wait(1)), 1)
        assert.equal(ep:consume(), ev)
    end
end

function testcase.trigger_counter_mode()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger(false, 'ctx'))

    -- test that trigger fires epoll event
    assert(ev:trigger())
    local nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    local oev, udata = assert(ep:consume())
    assert.equal(oev, ev)
    assert.equal(udata, 'ctx')
    assert.is_false(oev:is_eof())

    -- test that event does not fire after consume
    nevt = assert(ep:wait(0))
    assert.equal(nevt, 0)
end

function testcase.trigger_counter_mode_multiple()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())

    -- test that multiple triggers are coalesced into one event
    assert(ev:trigger())
    assert(ev:trigger())
    assert(ev:trigger())
    local nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    local oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- test that event does not fire after consume (all triggers consumed)
    nevt = assert(ep:wait(0))
    assert.equal(nevt, 0)
end

function testcase.trigger_is_received_by_only_one_process()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())
    assert(ev:trigger())
    assert.equal(assert(ep:wait(1)), 1)

    local p = assert(fork())
    if p:is_child() then
        assert.equal(ep:consume(), ev)
        return
    end
    assert(p:wait())

    -- test that consume skips the event without error
    local oev, _, _, _, err = ep:consume()
    assert.is_nil(oev)
    assert.is_nil(err)

    -- test that the event occurs again
    assert(ev:trigger())
    assert.equal(assert(ep:wait(1)), 1)
    assert.equal(ep:consume(), ev)
end

function testcase.trigger_semaphore_mode()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger(true))

    -- test that three triggers fire three separate consume events
    assert(ev:trigger())
    assert(ev:trigger())
    assert(ev:trigger())

    -- first consume
    local nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    local oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- second consume
    nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- third consume
    nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- no more events
    nevt = assert(ep:wait(0))
    assert.equal(nevt, 0)
end

function testcase.trigger_counter_mode_oneshot_rearm()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger(false))
    assert(ev:unwatch())
    assert(ev:as_oneshot())
    assert(ev:watch())

    -- fire the oneshot with multiple triggers
    assert(ev:trigger())
    assert(ev:trigger())
    assert(ev:trigger())
    local nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    local oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- test that re-watching does not immediately fire (eventfd must be drained on consume)
    assert(ev:watch())
    nevt = assert(ep:wait(0))
    assert.equal(nevt, 0)

    -- test that a subsequent trigger fires correctly after re-watch
    assert(ev:trigger())
    nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    oev = assert(ep:consume())
    assert.equal(oev, ev)
end

function testcase.trigger_semaphore_mode_oneshot_rearm()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger(true))
    assert(ev:unwatch())
    assert(ev:as_oneshot())
    assert(ev:watch())

    -- fire the oneshot with three triggers (counter=3)
    assert(ev:trigger())
    assert(ev:trigger())
    assert(ev:trigger())
    local nevt = assert(ep:wait(0.1))
    assert.equal(nevt, 1)
    local oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- test that re-watching fires immediately because counter=2 remains
    assert(ev:watch())
    nevt = assert(ep:wait(0))
    assert.equal(nevt, 1)
    oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- test that re-watching fires again because counter=1 remains
    assert(ev:watch())
    nevt = assert(ep:wait(0))
    assert.equal(nevt, 1)
    oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- test that re-watching does not fire because counter=0
    assert(ev:watch())
    nevt = assert(ep:wait(0))
    assert.equal(nevt, 0)
end

function testcase.trigger_returns_error_when_unwatched()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_trigger())
    assert(ev:unwatch())

    -- test that trigger returns error if event is not enabled
    local ok, err, errnum = ev:trigger()
    assert.is_false(ok)
    assert.equal(err, errno.EINPROGRESS.message)
    assert.equal(errnum, errno.EINPROGRESS.code)
end
