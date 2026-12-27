local testcase = require('testcase')
local socketpair = require('testcase.socketpair')
local epoll = require('epoll')
local errno = require('errno')
local signal = require('signal')

if not epoll.usable() then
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

function testcase.type()
    local ep = assert(epoll.new())
    local ev = ep:new_event()

    -- test that get the event type
    assert.equal(ev:type(), 'event')
end

function testcase.renew()
    local ep1 = assert(epoll.new())
    local ep2 = assert(epoll.new())
    local ev = ep1:new_event()

    -- test that renew event with other epoll
    assert(ev:renew(ep2))

    -- test that throws an error if invalid argument
    local err = assert.throws(function()
        ev:renew('invalid')
    end)
    assert.match(err, 'epoll expected')
end

function testcase.as_level_is_level()
    local ep = assert(epoll.new())
    local ev = ep:new_event()

    -- test that remove the oneshot flags
    assert(ev:as_oneshot())
    assert.is_false(ev:is_level())
    assert.equal(ev:as_level(), ev)
    assert.is_true(ev:is_level())

    -- test that remove the edge flag
    assert(ev:as_edge())
    assert.is_false(ev:is_level())
    assert.equal(ev:as_level(), ev)
    assert.is_true(ev:is_level())
end

function testcase.as_edge_is_edge()
    local ep = assert(epoll.new())
    local ev = ep:new_event()

    -- test that set the edge flags
    assert.is_false(ev:is_edge())
    assert.equal(ev:as_edge(), ev)
    assert.is_true(ev:is_edge())
end

function testcase.as_oneshot_is_oneshot()
    local ep = assert(epoll.new())
    local ev = ep:new_event()

    -- test that set the oneshot flags
    assert.is_false(ev:is_oneshot())
    assert.equal(ev:as_oneshot(), ev)
    assert.is_true(ev:is_oneshot())
end

function testcase.as_read_as_write()
    local ep = assert(epoll.new())
    local ev1 = ep:new_event()
    local ev2 = ep:new_event()
    local udata = {
        'context',
    }

    -- test that convert event to read event
    assert(ev1:as_read(Reader:fd(), udata))
    assert.match(ev1, '^epoll%.read: ', false)
    assert.equal(ev1:udata(), udata)
    assert.equal(#ep, 1)

    -- test that convert event to write event
    assert(ev2:as_write(Reader:fd(), udata))
    assert.match(ev2, '^epoll%.write: ', false)
    assert.equal(#ep, 2)

    -- test that return an error if fd is already registered
    local ev3 = ep:new_event()
    local _, err, errnum = ev3:as_read(Reader:fd(), udata)
    assert.is_nil(_)
    assert.equal(err, errno.EEXIST.message)
    assert.equal(errnum, errno.EEXIST.code)

    _, err, errnum = ev3:as_write(Reader:fd(), udata)
    assert.is_nil(_)
    assert.equal(err, errno.EEXIST.message)
    assert.equal(errnum, errno.EEXIST.code)

    -- test that cannot register same fd while the unwatched event owns it
    assert(ev1:unwatch())
    assert.equal(#ep, 1)
    _, err, errnum = ev3:as_read(Reader:fd(), udata)
    assert.is_nil(_)
    assert.equal(err, errno.EEXIST.message)
    assert.equal(errnum, errno.EEXIST.code)

    -- test that can register same fd after reverted
    assert(ev1:revert())
    assert(ev3:as_read(Reader:fd(), udata))
    assert.equal(#ep, 2)
end

-- consume all occurred events and return their user data in sorted order
local function consume_all(ep)
    local list = {}
    assert(ep:wait(0.1))
    local ev, udata = ep:consume()
    while ev do
        list[#list + 1] = udata
        ev, udata = ep:consume()
    end
    table.sort(list)
    return list
end

-- register an event of each type with the same identifier
local REGISTER = {
    read = function(ev)
        return ev:as_read(Reader:fd())
    end,
    write = function(ev)
        return ev:as_write(Reader:fd())
    end,
    signal = function(ev)
        return ev:as_signal(signal.SIGUSR1)
    end,
    timer = function(ev)
        return ev:as_timer(123, 10)
    end,
}

local function assert_eexist(ok, err, errnum)
    assert(not ok, 'must be failed')
    assert.equal(err, errno.EEXIST.message)
    assert.equal(errnum, errno.EEXIST.code)
end

function testcase.unwatched_event_owns_identifier()
    for _, register in pairs(REGISTER) do
        local ep = assert(epoll.new())
        local ev = assert(register(ep:new_event()))

        -- test that identifier cannot be registered while event is unwatched
        assert(ev:unwatch())
        assert_eexist(register(ep:new_event()))

        -- test that event can be watched again
        assert.is_true(ev:watch())
        assert.equal(#ep, 1)

        -- test that identifier can be registered after event is reverted
        assert(ev:revert())
        assert(register(ep:new_event()))
    end
end

function testcase.collected_event_releases_identifier()
    for _, register in pairs(REGISTER) do
        local ep = assert(epoll.new())
        local ev = assert(register(ep:new_event()))
        assert(ev:unwatch())

        -- test that event that failed to register does not release identifier
        assert_eexist(register(ep:new_event()))
        collectgarbage()
        collectgarbage()
        assert_eexist(register(ep:new_event()))

        -- test that identifier can be registered after event is collected
        ev = nil -- luacheck: ignore ev
        collectgarbage()
        collectgarbage()
        assert(register(ep:new_event()))
    end
end

function testcase.collected_event_that_udata_refers_to_releases_identifier()
    for _, register in pairs(REGISTER) do
        local ep = assert(epoll.new())
        local ev = assert(register(ep:new_event()))
        ev:udata({
            ev,
        })
        assert(ev:unwatch())

        -- test that identifier can be registered after event is collected
        ev = nil -- luacheck: ignore ev
        collectgarbage()
        collectgarbage()
        assert(register(ep:new_event()))
    end
end

function testcase.watch_after_opposite_event_is_registered()
    assert(Writer:write('test'))
    for _, v in ipairs({
        {
            'as_read',
            'as_write',
        },
        {
            'as_write',
            'as_read',
        },
    }) do
        local ep = assert(epoll.new())
        local ev1 = ep:new_event()
        local ev2 = ep:new_event()
        assert(ev1[v[1]](ev1, Reader:fd(), 'ev1'))
        assert(ev1:unwatch())
        assert(ev2[v[2]](ev2, Reader:fd(), 'ev2'))

        -- test that both events occur
        assert.is_true(ev1:watch())
        assert.equal(consume_all(ep), {
            'ev1',
            'ev2',
        })

        -- test that event occurs after the opposite event is reverted
        assert(ev2:revert())
        assert.equal(consume_all(ep), {
            'ev1',
        })
    end
end

function testcase.renew_fails_if_identifier_is_owned()
    for _, register in pairs(REGISTER) do
        local ep1 = assert(epoll.new())
        local ep2 = assert(epoll.new())
        local ev1 = assert(register(ep1:new_event()))
        local ev2 = assert(register(ep2:new_event()))

        -- test that event is still watched by the current epoll
        assert_eexist(ev1:renew(ep2))
        assert.is_true(ev1:is_enabled())
        assert.equal(#ep1, 1)
        assert_eexist(register(ep1:new_event()))

        -- test that fails even if the owner is unwatched
        assert(ev2:unwatch())
        assert_eexist(ev1:renew(ep2))

        -- test that the ownership is moved to the other epoll
        assert(ev2:revert())
        assert.is_true(ev1:renew(ep2))
        assert.equal(#ep1, 0)
        assert.equal(#ep2, 1)
        assert_eexist(register(ep2:new_event()))
        assert(register(ep1:new_event()))
    end
end

function testcase.renew_to_epoll_that_has_opposite_event()
    assert(Writer:write('test'))
    for _, v in ipairs({
        {
            'as_read',
            'as_write',
        },
        {
            'as_write',
            'as_read',
        },
    }) do
        local ep1 = assert(epoll.new())
        local ep2 = assert(epoll.new())
        local ev1 = ep1:new_event()
        local ev2 = ep2:new_event()
        assert(ev1[v[1]](ev1, Reader:fd(), 'ev1'))
        assert(ev2[v[2]](ev2, Reader:fd(), 'ev2'))

        -- test that both events occur
        assert.is_true(ev1:renew(ep2))
        assert.equal(ev1:ident(), Reader:fd())
        assert.equal(consume_all(ep2), {
            'ev1',
            'ev2',
        })
    end
end

function testcase.event_can_be_registered_after_failure()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    local fd = Writer:fd()
    Writer:close()

    -- test that return an error if fd is closed
    local _, err, errnum = ev:as_read(fd)
    assert.is_nil(_)
    assert.equal(err, errno.EBADF.message)
    assert.equal(errnum, errno.EBADF.code)
    assert.equal(ev:type(), 'event')
    assert.equal(#ep, 0)

    -- test that the same event and fd can be registered
    Reader:close()
    Reader, Writer = assert(socketpair())
    assert(ev:as_read(Reader:fd()))
    assert(ep:new_event():as_read(Writer:fd()))
    assert.equal(#ep, 2)
end

function testcase.as_signal()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    local udata = {
        'context',
    }

    -- test that convert event to signal event
    assert(ev:as_signal(signal.SIGINT, udata))
    assert.match(ev, '^epoll%.signal: ', false)
    assert.equal(ev:udata(), udata)
    assert.equal(#ep, 1)

    -- test that return an error if signal is already registered
    local ev2 = ep:new_event()
    local _, err, errnum = ev2:as_signal(signal.SIGINT, udata)
    assert.is_nil(_)
    assert.equal(err, errno.EEXIST.message)
    assert.equal(errnum, errno.EEXIST.code)

    -- test that return error if unsupported signal number
    assert(ev:revert())
    _, err, errnum = ev:as_signal(1234567890, udata)
    assert.is_nil(_)
    assert.equal(err, errno.EINVAL.message)
    assert.equal(errnum, errno.EINVAL.code)

    -- test that throws an error if invalid signal
    err = assert.throws(function()
        ev:as_signal('invalid', udata)
    end)
    assert.match(err, 'number expected')
end

function testcase.as_timer()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    local udata = {
        'context',
    }

    -- test that convert event to timer event
    assert(ev:as_timer(123, 10, udata))
    assert.match(ev, '^epoll%.timer: ', false)
    assert.equal(ev:udata(), udata)
    assert.equal(#ep, 1)

    -- test that return an error if ident is already registered
    local ev2 = ep:new_event()
    local _, err, errnum = ev2:as_timer(123, 10, udata)
    assert.is_nil(_)
    assert.equal(err, errno.EEXIST.message)
    assert.equal(errnum, errno.EEXIST.code)

    -- test that return error if invalid msec
    assert(ev:revert())
    _, err, errnum = ev:as_timer(123, -1, udata)
    assert.is_nil(_)
    assert.equal(err, errno.EINVAL.message)
    assert.equal(errnum, errno.EINVAL.code)

    -- test that throws an error if invalid timer
    err = assert.throws(function()
        ev:as_timer('invalid', udata)
    end)
    assert.match(err, 'number expected')
end
