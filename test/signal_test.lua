local testcase = require('testcase')
local fork = require('testcase.fork')
local sleep = require('testcase.timer').sleep
local getpid = require('testcase.getpid')
local epoll = require('epoll')
local errno = require('errno')
local signal = require('signal')

if not epoll.usable() then
    return
end

function testcase.type()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_signal(signal.SIGINT))

    -- test that get the event type
    assert.equal(ev:type(), 'signal')
end

function testcase.renew()
    local ep1 = assert(epoll.new())
    local ep2 = assert(epoll.new())
    local ev = ep1:new_event()
    assert(ev:as_signal(signal.SIGINT))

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
    assert(ev:as_signal(signal.SIGINT))
    assert.match(ev, '^epoll%.signal: ', false)

    -- test that revert event to initial state
    assert(ev:revert())
    assert.match(ev, '^epoll%.event: ', false)
end

function testcase.watch_unwatch()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_signal(signal.SIGUSR2))

    -- test that return false without error if event is already watched
    local ok, err, errnum = ev:watch()
    assert.is_false(ok)
    assert.is_nil(err)
    assert.is_nil(errnum)

    -- test that event occurs when signal is received
    assert.is_false(signal.isblock(signal.SIGUSR2))
    assert(signal.block(signal.SIGUSR2))
    assert.is_true(signal.isblock(signal.SIGUSR2))
    local pid = getpid()
    local p = assert(fork())
    if p:is_child() then
        sleep(0.1)
        assert(signal.kill(signal.SIGUSR2, pid))
        return
    end
    local nevt = assert(ep:wait())
    assert.equal(nevt, 1)
    local oev = assert(ep:consume())
    assert.equal(oev, ev)
    assert.is_true(oev:is_readable())
    assert.is_false(oev:is_writable())

    -- test that event does not occur when signal is not received
    nevt = assert(ep:wait(0.01))
    assert.equal(nevt, 0)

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

    -- test that return true if event will be watched
    ok, err, errnum = ev:watch()
    assert.is_true(ok)
    assert.is_nil(err)
    assert.is_nil(errnum)
end

function testcase.signal_is_received_by_only_one_epoll()
    local ep1 = assert(epoll.new())
    local ep2 = assert(epoll.new())
    local ev1 = ep1:new_event()
    local ev2 = ep2:new_event()
    assert(ev1:as_signal(signal.SIGUSR2))
    assert(ev2:as_signal(signal.SIGUSR2))
    assert(signal.block(signal.SIGUSR2))

    -- test that consume skips the event if the signal is already received
    assert(signal.kill(signal.SIGUSR2, getpid()))
    assert.equal(assert(ep1:wait(1)), 1)
    assert.equal(assert(ep2:wait(1)), 1)
    assert.equal(ep1:consume(), ev1)
    local ev, udata, disabled, eof, err, errnum = ep2:consume()
    assert.is_nil(ev)
    assert.is_nil(udata)
    assert.is_nil(disabled)
    assert.is_nil(eof)
    assert.is_nil(err)
    assert.is_nil(errnum)

    -- test that wait does not block if the signal is already received
    assert(signal.kill(signal.SIGUSR2, getpid()))
    assert.equal(assert(ep1:wait(1)), 1)
    assert.equal(assert(ep2:wait(1)), 1)
    assert.equal(ep1:consume(), ev1)
    assert.equal(assert(ep2:wait(0.01)), 0)

    -- test that the skipped event receives the next signal
    assert(signal.kill(signal.SIGUSR2, getpid()))
    assert.equal(assert(ep2:wait(1)), 1)
    assert.equal(ep2:consume(), ev2)
end

function testcase.oneshot_signal_is_received_by_only_one_epoll()
    local ep1 = assert(epoll.new())
    local ep2 = assert(epoll.new())
    local ev1 = ep1:new_event()
    local ev2 = ep2:new_event()
    assert(ev1:as_oneshot())
    assert(ev2:as_oneshot())
    assert(ev1:as_signal(signal.SIGUSR2))
    assert(ev2:as_signal(signal.SIGUSR2))
    assert(signal.block(signal.SIGUSR2))

    -- test that the skipped event is not disabled
    assert(signal.kill(signal.SIGUSR2, getpid()))
    assert.equal(assert(ep1:wait(1)), 1)
    assert.equal(assert(ep2:wait(1)), 1)
    assert.equal(ep1:consume(), ev1)
    assert.is_false(ev1:is_enabled())
    assert.is_nil(ep2:consume())
    assert.is_true(ev2:is_enabled())

    -- test that the skipped event receives the next signal only once
    assert(signal.kill(signal.SIGUSR2, getpid()))
    assert.equal(assert(ep2:wait(1)), 1)
    local ev, _, disabled = ep2:consume()
    assert.equal(ev, ev2)
    assert.is_true(disabled)
    assert.is_false(ev2:is_enabled())
end

function testcase.is_enabled()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_signal(signal.SIGINT))

    -- test that return true if event is enabled
    assert.is_true(ev:is_enabled())

    -- test that return false if event is not enabled
    assert(ev:unwatch())
    assert.is_false(ev:is_enabled())
end

function testcase.as_level_is_level()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_signal(signal.SIGINT))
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
    assert(ev:as_signal(signal.SIGINT))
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
    assert(ev:as_signal(signal.SIGINT))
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
    assert(ev:as_signal(signal.SIGINT))

    -- test that return ident
    assert.equal(ev:ident(), signal.SIGINT)

    -- test that return error if signal is invalid
    assert(ev:revert())
    local _, err, errnum = ev:as_signal(1234567890)
    assert.is_nil(_)
    assert.equal(err, errno.EINVAL.message)
    assert.equal(errnum, errno.EINVAL.code)
end

function testcase.udata()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_signal(signal.SIGINT, 'test'))

    -- test that set udata and return previous udata
    assert.equal(ev:udata(nil), 'test')

    -- test that return nil
    assert.is_nil(ev:udata())
end

function testcase.getinfo()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_signal(signal.SIGINT))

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

