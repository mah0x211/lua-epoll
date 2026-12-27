local testcase = require('testcase')
local socketpair = require('testcase.socketpair')
local nanotime = require('testcase.timer').nanotime
local epoll = require('epoll')
local EEXIST = require('errno').EEXIST.code
-- true if test/no_pwait2.c is preloaded
local NO_PWAIT2 = (os.getenv('LD_PRELOAD') or ''):find('no_pwait2', 1, true) ~=
                      nil

if not epoll.usable() then
    function testcase.usable()
        -- test that return true on supported platform
        assert.is_false(epoll.usable())
    end

    function testcase.new()
        -- test that create a new epoll
        local err = assert.throws(epoll.new)
        assert.match(err, 'epoll is not supported on this platform')
    end

    return
end

local Reader
local Writer

function testcase.before_each()
    for _, sock in pairs({
        Reader,
        Writer,
    }) do
        if sock then
            sock:close()
        end
    end

    Reader, Writer = assert(socketpair())
end

function testcase.usable()
    -- test that return true on supported platform
    assert.is_true(epoll.usable())
end

function testcase.new()
    -- test that create a new epoll
    local ep = assert(epoll.new())
    assert.match(ep, '^epoll: ', false)
end

function testcase.renew()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_oneshot())
    assert(ev:as_write(Writer:fd()))

    local nevt = assert(ep:wait())
    assert.equal(nevt, 1)
    assert.is_true(ev:is_enabled())

    -- test that renew a epoll file descriptor and unconsumed events will be disabled
    assert(ep:renew())
    assert.is_false(ev:is_enabled())
    assert.is_nil(ep:consume())
end

function testcase.new_event()
    local ep = assert(epoll.new())

    -- test that create a new event
    local ev = ep:new_event()
    assert.match(ev, '^epoll%.event: ', false)
end

function testcase.len()
    local ep = assert(epoll.new())
    local ev = ep:new_event()

    -- test that return number of registered events
    assert.equal(#ep, 0)
    assert(ev:as_read(Reader:fd()))
    assert.equal(#ep, 1)
    ev:unwatch()
    assert.equal(#ep, 0)
end

function testcase.wait()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    local ctx = {
        'context',
    }
    assert(Writer:write('test'))

    -- test that return 0 if no events registered
    local nevt = assert(ep:wait())
    assert.equal(nevt, 0)

    -- test that return 1
    assert(ev:as_read(Reader:fd(), ctx))
    nevt = assert(ep:wait())
    assert.equal(nevt, 1)
    Reader:read()

    -- test that return 0 if timeout
    nevt = assert(ep:wait(0.01))
    assert.equal(nevt, 0)

    -- test that event occurred repeatedly as default
    assert(Writer:write('test'))
    nevt = assert(ep:wait())
    assert.equal(nevt, 1)
end

function testcase.wait_for_increasing_number_of_events()
    local ep = assert(epoll.new())
    local evs = {}

    -- test that return all events even if the number of the events is increased
    for i = 1, 70 do
        local ev = assert(ep:new_event():as_trigger())
        assert(ev:trigger())
        evs[ev] = i

        assert.equal(assert(ep:wait()), i)
        local consumed = {}
        for _ = 1, i do
            local oev = assert(ep:consume())
            assert.not_nil(evs[oev])
            assert.is_nil(consumed[oev])
            consumed[oev] = true
            assert(oev:trigger())
        end
        assert.is_nil(ep:consume())
    end
end

function testcase.wait_for_less_than_1_msec()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_read(Reader:fd()))

    -- use the shortest time, because the process may be suspended at any time
    local elapsed = math.huge
    for _ = 1, 10 do
        local t = nanotime()
        local nevt = assert(ep:wait(0.0005))
        elapsed = math.min(elapsed, nanotime() - t)
        assert.equal(nevt, 0)
    end
    if NO_PWAIT2 then
        -- test that return immediately because the fraction is truncated
        assert.less(elapsed, 0.0005)
    else
        -- test that wait for a fraction of a millisecond
        -- NOTE: this fails if the system does not support epoll_pwait2
        assert.greater_or_equal(elapsed, 0.0005)
    end

    -- test that return immediately if timeout is 0
    local nevt = assert(ep:wait(0))
    assert.equal(nevt, 0)
end

function testcase.wait_with_huge_timeout()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_read(Reader:fd()))
    assert(Writer:write('test'))

    -- test that accept a timeout that exceeds the limit of the system
    local nevt = assert(ep:wait(math.huge))
    assert.equal(nevt, 1)
end

function testcase.unconsumed_events_will_be_consumed_in_wait()
    local ep = assert(epoll.new())
    local ev1 = ep:new_event()
    local ev2 = ep:new_event()
    assert(Writer:write('test'))

    assert(ev1:as_oneshot())
    assert(ev1:as_read(Reader:fd()))
    assert(ev2:as_oneshot())
    assert(ev2:as_write(Writer:fd()))
    -- epoll remove descriptor if it is closed

    local nevt = assert(ep:wait())
    assert.equal(nevt, 2)
    assert.is_true(ev1:is_enabled())
    assert.is_true(ev2:is_enabled())

    -- test that wait() will consume unconsumed events
    nevt = assert(ep:wait())
    assert.equal(nevt, 0)
    assert.is_false(ev1:is_enabled())
    assert.is_false(ev2:is_enabled())
end

function testcase.consume()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(Writer:write('test'))
    assert(ev:as_read(Reader:fd(), {
        'context',
    }))

    -- test that return number of occurred events
    assert.equal(assert(ep:wait()), 1)
    local oev, ctx, disabled, eof, err, errno = assert(ep:consume())
    assert.equal(oev, ev)
    assert.equal(ctx, {
        'context',
    })
    assert.is_nil(disabled)
    assert.is_nil(eof)
    assert.is_false(oev:is_eof())
    assert.is_nil(err)
    assert.is_nil(errno)

    -- test that return nil if consumed all events
    oev = ep:consume()
    assert.is_nil(oev)
end

function testcase.eof_event_will_be_disabled_in_consume()
    local ep = assert(epoll.new())
    assert(Writer:write('test'))
    local ev = ep:new_event()
    assert(ev:as_read(Reader:fd(), {
        'context',
    }))

    -- test that return number of occurred events
    Writer:close()
    assert.equal(assert(ep:wait()), 1)
    local oev, ctx, disabled, eof, err, errno = assert(ep:consume())
    assert.equal(oev, ev)
    assert.equal(ctx, {
        'context',
    })
    assert.is_true(disabled)
    assert.is_true(eof)
    assert.is_true(oev:is_eof())
    assert.is_nil(err)
    assert.is_nil(errno)

    assert.equal(#ep, 0)
    assert.equal(ev:getinfo('occurred'), {
        ident = Reader:fd(),
        eof = true,
        udata = {
            'context',
        },
    })

    -- test that return nil if consumed all events
    ev = ep:consume()
    assert.is_nil(ev)
end

-- replace the Reader with a new socket that has the same descriptor number
local function reopen_reader()
    local fd = Reader:fd()
    Reader:close()
    Writer:close()
    Reader, Writer = assert(socketpair())
    if Writer:fd() == fd then
        Reader, Writer = Writer, Reader
    end
    assert.equal(Reader:fd(), fd)
end

function testcase.unconsumed_event_is_not_delivered_to_new_event()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_read(Reader:fd(), 'old'))
    Writer:close()
    assert.equal(assert(ep:wait()), 1)

    -- test that the eof of the closed socket does not disable the new event
    assert(ev:revert())
    reopen_reader()
    local newev = ep:new_event()
    assert(newev:as_read(Reader:fd(), 'new'))
    assert.is_nil(ep:consume())
    assert.is_true(newev:is_enabled())

    -- test that the new event occurs
    assert(Writer:write('test'))
    assert.equal(assert(ep:wait()), 1)
    local oev, udata, disabled = ep:consume()
    assert.equal(oev, newev)
    assert.equal(udata, 'new')
    assert.is_nil(disabled)
end

function testcase.unconsumed_event_is_not_delivered_to_reused_event()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_read(Reader:fd(), 'old'))
    Writer:close()
    assert.equal(assert(ep:wait()), 1)

    -- test that the eof of the closed socket does not disable the same event
    -- instance registered for the new socket
    assert(ev:revert())
    reopen_reader()
    assert(ev:as_read(Reader:fd(), 'new'))
    assert.is_nil(ep:consume())
    assert.is_true(ev:is_enabled())
end

function testcase.unconsumed_event_does_not_disable_new_event_in_wait()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_read(Reader:fd()))
    assert(Writer:write('test'))
    assert.equal(assert(ep:wait()), 1)

    -- test that the oneshot event is not disabled when the wait method discards
    -- the unconsumed event
    assert(ev:revert())
    reopen_reader()
    local newev = ep:new_event()
    assert(newev:as_oneshot())
    assert(newev:as_read(Reader:fd()))
    assert.equal(assert(ep:wait(0)), 0)
    assert.is_true(newev:is_enabled())
end

function testcase.unconsumed_event_is_discarded_by_unwatch()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_edge())
    assert(ev:as_read(Reader:fd()))
    assert(Writer:write('test'))
    assert.equal(assert(ep:wait()), 1)

    -- test that the event retrieved before unwatch is discarded
    assert(ev:unwatch())
    assert(ev:watch())
    assert.is_nil(ep:consume())

    -- test that the event occurs again because it is still readable
    assert.equal(assert(ep:wait()), 1)
    assert.equal(ep:consume(), ev)
end

function testcase.oneshot_event_will_be_disabled_in_consume()
    local ep = assert(epoll.new())
    assert(Writer:write('test'))
    local ev = ep:new_event()
    ev:as_oneshot()
    assert(ev:as_read(Reader:fd(), {
        'context',
    }))

    -- test that oneshot-trigger event
    assert.equal(assert(ep:wait()), 1)
    local oev, ctx, disabled, eof, err, errno = assert(ep:consume())
    assert.equal(oev, ev)
    assert.equal(ctx, {
        'context',
    })
    assert.is_true(disabled)
    assert.is_nil(eof)
    assert.is_false(oev:is_eof())
    assert.is_nil(err)
    assert.is_nil(errno)

    assert.equal(#ep, 0)
    assert.equal(ev:getinfo('occurred'), {
        ident = Reader:fd(),
        udata = {
            'context',
        },
    })

    -- test that onshot-event will be deleted after event occurred
    assert.equal(#ep, 0)
    assert.equal(assert(ep:wait(0.01)), 0)

    -- test that fd cannot be registered with a new event until the disabled
    -- event is reverted
    local newev = ep:new_event()
    local ok, _, errnum = newev:as_read(Reader:fd())
    assert.is_nil(ok)
    assert.equal(errnum, EEXIST)
    assert(ev:revert())
    assert(newev:as_read(Reader:fd()))
end

function testcase.edge_triggered_event_will_not_repeat()
    local ep = assert(epoll.new())
    assert(Writer:write('test'))
    local ev = ep:new_event()
    ev:as_edge()
    assert(ev:as_read(Reader:fd(), {
        'context',
    }))

    -- test that edge-trigger event
    assert.equal(assert(ep:wait()), 1)
    local oev, ctx, disabled, eof, err, errno = assert(ep:consume())
    assert.equal(oev, ev)
    assert.equal(ctx, {
        'context',
    })
    assert.is_nil(disabled)
    assert.is_nil(eof)
    assert.is_false(oev:is_eof())
    assert.is_nil(err)
    assert.is_nil(errno)

    assert.equal(ev:getinfo('occurred'), {
        ident = Reader:fd(),
        udata = {
            'context',
        },
    })
    assert.equal(#ep, 1)

    -- test that event does not occur repeatedly
    assert.equal(assert(ep:wait(0.01)), 0)

    -- test that event occur if descriptor has changed
    assert(Writer:write('test'))
    assert.equal(assert(ep:wait()), 1)
end

