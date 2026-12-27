local testcase = require('testcase')
local fork = require('testcase.fork')
local nanotime = require('testcase.timer').nanotime
local epoll = require('epoll')
local errno = require('errno')

if not epoll.usable() then
    return
end

function testcase.type()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.01))

    -- test that get the event type
    assert.equal(ev:type(), 'timer')
end

function testcase.renew()
    local ep1 = assert(epoll.new())
    local ep2 = assert(epoll.new())
    local ev = ep1:new_event()
    assert(ev:as_timer(1, 0.01))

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
    assert(ev:as_timer(1, 0.01))
    assert.match(ev, '^epoll%.timer: ', false)

    -- test that revert event to initial state
    assert(ev:revert())
    assert.match(ev, '^epoll%.event: ', false)
end

function testcase.watch_unwatch()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.1))

    -- test that return false without error if event is already watched
    local ok, err, errnum = ev:watch()
    assert.is_false(ok)
    assert.is_nil(err)
    assert.is_nil(errnum)

    -- test that event occurs when timer is expired
    local nevt = assert(ep:wait())
    assert.equal(nevt, 1)
    local oev = assert(ep:consume())
    assert.equal(oev, ev)

    -- test that event not occurs if timer is not expired
    nevt = assert(ep:wait(0.005))
    assert.equal(nevt, 0)

    -- test that return true if event is watched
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

function testcase.unconsumed_event_is_not_delivered_to_new_timer()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.01))
    assert.equal(assert(ep:wait()), 1)

    -- test that consume does not block until the new timer expires
    assert(ev:revert())
    local newev = ep:new_event()
    assert(newev:as_timer(2, 0.2))
    local t = nanotime()
    assert.is_nil(ep:consume())
    assert.less(nanotime() - t, 0.1)

    -- test that the new timer expires
    assert.equal(assert(ep:wait()), 1)
    assert.equal(ep:consume(), newev)
end

function testcase.timer_expiration_is_received_by_only_one_process()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.5))
    assert.equal(assert(ep:wait()), 1)

    local p = assert(fork())
    if p:is_child() then
        assert.equal(ep:consume(), ev)
        return
    end
    assert(p:wait())

    -- test that consume does not block until the timer expires again
    local t = nanotime()
    assert.is_nil(ep:consume())
    assert.less(nanotime() - t, 0.1)
    assert.is_true(ev:is_enabled())

    -- test that the timer expires again
    assert.equal(assert(ep:wait()), 1)
    assert.equal(ep:consume(), ev)
end

function testcase.is_enabled()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.01))

    -- test that return true if event is enabled
    assert.is_true(ev:is_enabled())

    -- test that return false if event is not enabled
    assert(ev:unwatch())
    assert.is_false(ev:is_enabled())
end

function testcase.as_level_is_level()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.01))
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
    assert(ev:as_timer(1, 0.01))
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
    assert(ev:as_timer(1, 0.01))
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
    assert(ev:as_timer(1, 0.01))

    -- test that return ident
    assert.equal(ev:ident(), 1)

    -- test that return error if signal is invalid
    assert(ev:revert())
    local _, err, errnum = ev:as_timer(1, -10)
    assert.is_nil(_)
    assert.equal(err, errno.EINVAL.message)
    assert.equal(errnum, errno.EINVAL.code)
end

function testcase.udata()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.01, 'test'))

    -- test that set udata and return previous udata
    assert.equal(ev:udata(nil), 'test')

    -- test that return nil
    assert.is_nil(ev:udata())
end

function testcase.getinfo()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_timer(1, 0.01))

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

function testcase.many_identifiers()
    local ep = assert(epoll.new())
    local idents = {
        0,
        -1,
        2147483647,
        -2147483648,
    }
    for i = 1, 30 do
        idents[#idents + 1] = i
        idents[#idents + 1] = -i * 1024
        idents[#idents + 1] = i * 65536
    end
    local evs = {}
    for _, ident in ipairs(idents) do
        evs[ident] = assert(ep:new_event():as_timer(ident, 10))
    end

    local function assert_eexist(ident)
        local ev, err, eno = ep:new_event():as_timer(ident, 10)
        assert.is_nil(ev)
        assert.is_string(err)
        assert.equal(eno, errno.EEXIST.code)
    end

    -- test that all identifiers are owned
    for _, ident in ipairs(idents) do
        assert.equal(evs[ident]:ident(), ident)
        assert_eexist(ident)
    end

    -- test that only the identifiers of the reverted events are released
    for i = 1, #idents, 2 do
        assert(evs[idents[i]]:revert())
    end
    for i, ident in ipairs(idents) do
        if i % 2 == 0 then
            assert_eexist(ident)
        else
            assert(evs[ident]:as_timer(ident, 10))
        end
    end
    assert.equal(#ep, #idents)
end
