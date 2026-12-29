local testcase = require('testcase')
local socketpair = require('testcase.socketpair')
local epoll = require('epoll')
local errno = require('errno')

if not epoll.usable() then
    return
end

local Sock
local Peer

local function reopen()
    for _, sock in pairs({
        Sock,
        Peer,
    }) do
        if sock then
            sock:close()
        end
    end

    Sock, Peer = assert(socketpair())
end

function testcase.before_each()
    reopen()
end

-- fill the send buffer of the Sock
local function fill_sndbuf()
    Sock:nonblock(true)
    local data = string.rep('x', 4096)
    while Sock:write(data) do
    end
end

-- read all data sent by the Sock
local function drain_peer()
    Peer:nonblock(true)
    while Peer:read() do
    end
end

function testcase.type()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_rdwr(Sock:fd()))

    -- test that get the event type
    assert.equal(ev:type(), 'rdwr')
    assert.match(ev, '^epoll%.rdwr: ', false)
    assert.equal(ev:ident(), Sock:fd())
    assert.equal(#ep, 1)
end

function testcase.as_rdwr_error()
    local ep = assert(epoll.new())
    local fd = Sock:fd()

    -- test that return EEXIST if the read or write event is already registered
    for _, method in ipairs({
        'as_read',
        'as_write',
        'as_rdwr',
    }) do
        local reg = ep:new_event()
        assert(reg[method](reg, fd))
        local ev, err, errnum = ep:new_event():as_rdwr(fd)
        assert.is_nil(ev)
        assert.equal(err, errno.EEXIST.message)
        assert.equal(errnum, errno.EEXIST.code)
        assert(reg:revert())
    end

    -- test that the read and write events cannot be registered while the fd is
    -- used by the event, even if it is not watched
    local reg = ep:new_event()
    assert(reg:as_rdwr(fd))
    assert(reg:unwatch())
    for _, method in ipairs({
        'as_read',
        'as_write',
    }) do
        local ev = ep:new_event()
        local _, err, errnum = ev[method](ev, fd)
        assert.equal(err, errno.EEXIST.message)
        assert.equal(errnum, errno.EEXIST.code)
    end
    assert(reg:revert())
    assert(ep:new_event():as_read(fd))

    -- test that return EINVAL if the event is exclusive
    local ev, err, errnum = ep:new_event(true):as_rdwr(Peer:fd())
    assert.is_nil(ev)
    assert.equal(err, errno.EINVAL.message)
    assert.equal(errnum, errno.EINVAL.code)

    -- test that return EBADF if the fd is invalid
    ev, err, errnum = ep:new_event():as_rdwr(-1)
    assert.is_nil(ev)
    assert.equal(err, errno.EBADF.message)
    assert.equal(errnum, errno.EBADF.code)
end

function testcase.consume_each_side()
    for _, method in ipairs({
        'as_level',
        'as_edge',
    }) do
        reopen()
        local ep = assert(epoll.new())
        local ev = ep:new_event()
        assert(ev[method](ev))
        assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
        assert.is_false(ev:is_readable())
        assert.is_false(ev:is_writable())

        -- test that only the write side occurs
        assert.equal(assert(ep:wait(1)), 1)
        local oev, udata, disabled, eof = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, 'wr')
        assert.is_nil(disabled)
        assert.is_nil(eof)
        assert.is_false(ev:is_readable())
        assert.is_true(ev:is_writable())
        assert.is_nil(ep:consume())

        -- test that both sides are consumed separately, and that the number of
        -- events includes both of them
        assert(Peer:write('test'))
        assert.equal(assert(ep:wait(1)), 2)
        oev, udata, disabled, eof = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, 'rd')
        assert.is_nil(disabled)
        assert.is_nil(eof)
        assert.is_true(ev:is_readable())
        assert.is_false(ev:is_writable())
        assert.equal(ev:getinfo('occurred').udata, 'rd')
        oev, udata, disabled, eof = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, 'wr')
        assert.is_nil(disabled)
        assert.is_nil(eof)
        assert.is_false(ev:is_readable())
        assert.is_true(ev:is_writable())
        assert.equal(ev:getinfo('occurred').udata, 'wr')
        assert.is_nil(ep:consume())

        -- test that only the read side occurs while the send buffer is full
        assert(Sock:read())
        fill_sndbuf()
        ep:wait(0)
        assert(Peer:write('test'))
        assert.equal(assert(ep:wait(1)), 1)
        oev, udata = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, 'rd')
        assert.is_nil(ep:consume())

        -- test that the write side occurs when the peer has read the data
        assert(Sock:read())
        ep:wait(0)
        drain_peer()
        assert.equal(assert(ep:wait(1)), 1)
        oev, udata = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, 'wr')
        assert.is_nil(ep:consume())
    end
end

function testcase.unwatch_and_watch_one_side()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert(Peer:write('test'))

    -- test that the write side does not occur
    assert.is_true(ev:unwatch('write'))
    assert.is_false(ev:unwatch('write'))
    assert.is_true(ev:is_enabled())
    assert.equal(#ep, 1)
    assert.equal(assert(ep:wait(1)), 1)
    assert.equal(select(2, ep:consume()), 'rd')
    assert.is_nil(ep:consume())

    -- test that both sides occur again
    assert.is_true(ev:watch('write'))
    assert.is_false(ev:watch('write'))
    assert.is_false(ev:watch())
    assert.equal(assert(ep:wait(1)), 2)
    assert.equal(select(2, ep:consume()), 'rd')
    assert.equal(select(2, ep:consume()), 'wr')

    -- test that the read side does not occur
    assert.is_true(ev:unwatch('read'))
    assert.equal(assert(ep:wait(1)), 1)
    assert.equal(select(2, ep:consume()), 'wr')
    assert.is_nil(ep:consume())

    -- test that the event is disabled if both sides are unwatched
    assert.is_true(ev:unwatch('write'))
    assert.is_false(ev:is_enabled())
    assert.equal(#ep, 0)
    assert.is_false(ev:unwatch())
    Peer:close()
    assert.equal(assert(ep:wait(0.01)), 0)

    -- test that only the specified side is watched
    reopen()
    assert(ev:revert())
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert(Peer:write('test'))
    assert.is_true(ev:unwatch())
    assert.is_true(ev:watch('read'))
    assert.equal(assert(ep:wait(1)), 1)
    assert.equal(select(2, ep:consume()), 'rd')

    -- test that both sides are watched if the side is not specified
    assert.is_true(ev:watch())
    assert.equal(assert(ep:wait(1)), 2)

    -- test that throws an error if the side is invalid
    for _, method in ipairs({
        'watch',
        'unwatch',
    }) do
        local err = assert.throws(function()
            ev[method](ev, 'invalid')
        end)
        assert.match(err, 'invalid option')
    end
end

function testcase.watch_one_side_reports_active_state_in_edge_trigger()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_edge())
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert(ev:unwatch('write'))
    ep:wait(0)

    -- test that the write side occurs whenever it is watched
    for _ = 1, 3 do
        assert.equal(assert(ep:wait(0.01)), 0)
        assert(ev:watch('write'))
        assert.equal(assert(ep:wait(1)), 1)
        assert.equal(select(2, ep:consume()), 'wr')
        assert(ev:unwatch('write'))
    end
end

function testcase.unwatched_side_is_not_consumed()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert(Peer:write('test'))

    -- test that the write side is discarded if it is unwatched after the read
    -- side is consumed
    assert.equal(assert(ep:wait(1)), 2)
    assert.equal(select(2, ep:consume()), 'rd')
    assert(ev:unwatch('write'))
    assert.is_nil(ep:consume())

    -- test that the read side is discarded if it is unwatched before consuming
    assert(ev:watch('write'))
    assert.equal(assert(ep:wait(1)), 2)
    assert(ev:unwatch('read'))
    assert.equal(select(2, ep:consume()), 'wr')
    assert.is_nil(ep:consume())

    -- test that the event that occurred before the side is watched again is
    -- discarded and occurs again in the next wait
    assert(ev:watch('read'))
    assert.equal(assert(ep:wait(1)), 2)
    assert.equal(select(2, ep:consume()), 'rd')
    assert(ev:unwatch('write'))
    assert(ev:watch('write'))
    assert.is_nil(ep:consume())
    assert.equal(assert(ep:wait(1)), 2)

    -- test that the write side is discarded if the event is reverted
    assert.equal(select(2, ep:consume()), 'rd')
    assert(ev:revert())
    assert.is_nil(ep:consume())

    -- test that the write side is not delivered to a new event of the same fd
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert.equal(assert(ep:wait(1)), 2)
    assert.equal(select(2, ep:consume()), 'rd')
    assert(ev:revert())
    local wev = ep:new_event()
    assert(wev:as_write(Sock:fd(), 'new'))
    assert.is_nil(ep:consume())
    assert.equal(assert(ep:wait(1)), 1)
    assert.equal(ep:consume(), wev)
end

function testcase.unconsumed_side_will_be_consumed_in_wait()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_oneshot())
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert(Peer:write('test'))

    -- test that the write side that is not consumed is disabled in wait
    assert.equal(assert(ep:wait(1)), 2)
    assert.equal(select(2, ep:consume()), 'rd')
    assert.is_true(ev:is_enabled())
    assert.equal(assert(ep:wait(0.01)), 0)
    assert.is_false(ev:is_enabled())
    assert.is_nil(ep:consume())
end

function testcase.eof_disables_only_read_side()
    for _, method in ipairs({
        'as_level',
        'as_edge',
        'as_oneshot',
    }) do
        reopen()
        local ep = assert(epoll.new())
        local ev = ep:new_event()
        assert(ev[method](ev))
        assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
        assert(Peer:shutwr())

        -- test that the read side is disabled when the peer stopped sending
        assert.equal(assert(ep:wait(1)), 2)
        local oev, udata, disabled, eof = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, 'rd')
        assert.is_true(disabled)
        assert.is_true(eof)
        assert.is_true(ev:is_readable())
        assert.is_true(ev:is_eof())
        assert.is_true(ev:is_enabled())

        -- test that the write side is not affected
        oev, udata, disabled, eof = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, 'wr')
        assert.equal(disabled, method == 'as_oneshot' or nil)
        assert.is_nil(eof)
        assert.is_true(ev:is_writable())
        assert.is_false(ev:is_eof())

        -- test that the eof is not reported again
        if method ~= 'as_oneshot' then
            assert.is_true(ev:is_enabled())
            assert(ev:unwatch('write'))
            assert(ev:watch('write'))
            assert.equal(assert(ep:wait(1)), 1)
            udata, disabled, eof = select(2, ep:consume())
            assert.equal(udata, 'wr')
            assert.is_nil(disabled)
            assert.is_nil(eof)
        end
    end
end

function testcase.hup_disables_both_sides()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    Peer:close()

    -- test that both sides are disabled
    assert.equal(assert(ep:wait(1)), 2)
    for _, side in ipairs({
        'rd',
        'wr',
    }) do
        assert.is_true(ev:is_enabled())
        local oev, udata, disabled, eof, err = ep:consume()
        assert.equal(oev, ev)
        assert.equal(udata, side)
        assert.is_true(disabled)
        assert.is_true(eof)
        assert.is_nil(err)
        assert.equal(ev:is_readable(), side == 'rd')
        assert.equal(ev:is_writable(), side == 'wr')
    end
    assert.is_false(ev:is_enabled())
    assert.equal(#ep, 0)
    assert.is_nil(ep:consume())
    assert.equal(assert(ep:wait(0.01)), 0)
end

function testcase.oneshot_disables_only_occurred_side()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_oneshot())
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert.is_true(ev:is_oneshot())

    -- test that the write side is disabled
    assert.equal(assert(ep:wait(1)), 1)
    local udata, disabled, eof = select(2, ep:consume())
    assert.equal(udata, 'wr')
    assert.is_true(disabled)
    assert.is_nil(eof)
    assert.is_true(ev:is_enabled())
    assert.equal(assert(ep:wait(0.01)), 0)

    -- test that the read side is still watched
    assert(Peer:write('test'))
    assert.equal(assert(ep:wait(1)), 1)
    udata, disabled = select(2, ep:consume())
    assert.equal(udata, 'rd')
    assert.is_true(disabled)
    assert.is_false(ev:is_enabled())
    assert.equal(assert(ep:wait(0.01)), 0)

    -- test that the specified side can be watched again
    assert.is_true(ev:watch('write'))
    assert.equal(assert(ep:wait(1)), 1)
    assert.equal(select(2, ep:consume()), 'wr')
    assert.is_false(ev:is_enabled())
end

function testcase.udata()
    local ep = assert(epoll.new())
    local ev = ep:new_event()

    local function consume_udata()
        assert.equal(assert(ep:wait(1)), 2)
        local _, rd = ep:consume()
        local _, wr = ep:consume()
        return rd, wr
    end
    assert(Peer:write('test'))

    -- test that both sides use the same udata if only one is specified
    assert(ev:as_rdwr(Sock:fd(), 'both'))
    assert.equal({
        consume_udata(),
    }, {
        'both',
        'both',
    })

    -- test that replace udata of the specified side and return previous one
    assert.equal(ev:udata('wr', 'write'), 'both')
    assert.equal(ev:udata('rd', 'read'), 'both')
    assert.equal({
        ev:udata(),
    }, {
        'rd',
        'wr',
    })
    assert.equal({
        consume_udata(),
    }, {
        'rd',
        'wr',
    })

    -- test that the removed udata is not replaced with the opposite one
    assert.equal(ev:udata(nil, 'write'), 'wr')
    local rd, wr = consume_udata()
    assert.equal(rd, 'rd')
    assert.is_nil(wr)

    -- test that replace udata of both sides
    rd, wr = ev:udata('new')
    assert.equal(rd, 'rd')
    assert.is_nil(wr)
    assert.equal({
        consume_udata(),
    }, {
        'new',
        'new',
    })
    assert.equal(ev:getinfo('registered').udata, 'new')

    -- test that udata is removed by revert
    assert(ev:revert())
    assert(ev:as_rdwr(Sock:fd()))
    rd, wr = consume_udata()
    assert.is_nil(rd)
    assert.is_nil(wr)

    -- test that only the udata of the write side is specified
    assert(ev:revert())
    assert(ev:as_rdwr(Sock:fd(), nil, 'wr'))
    rd, wr = consume_udata()
    assert.is_nil(rd)
    assert.equal(wr, 'wr')

    -- test that throws an error if the side is invalid
    local err = assert.throws(function()
        ev:udata('test', 'invalid')
    end)
    assert.match(err, 'invalid option')
end

function testcase.revert()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_rdwr(Sock:fd()))
    assert.equal(assert(ep:wait(1)), 1)
    assert(ep:consume())
    assert.is_true(ev:is_writable())

    -- test that revert event to initial state
    assert(ev:revert())
    assert.match(ev, '^epoll%.event: ', false)
    assert.equal(#ep, 0)

    -- test that the occurred side is cleared
    assert(ev:as_rdwr(Sock:fd()))
    assert.is_false(ev:is_readable())
    assert.is_false(ev:is_writable())
end

function testcase.renew()
    local ep1 = assert(epoll.new())
    local ep2 = assert(epoll.new())
    local ev = ep1:new_event()
    assert(ev:as_rdwr(Sock:fd(), 'rd', 'wr'))
    assert(ev:unwatch('write'))
    assert(Peer:write('test'))

    -- test that only the watched side is watched in the other epoll
    assert(ev:renew(ep2))
    assert.equal(#ep1, 0)
    assert.equal(#ep2, 1)
    assert.equal(assert(ep1:wait(0)), 0)
    assert.equal(assert(ep2:wait(1)), 1)
    assert.equal(select(2, ep2:consume()), 'rd')
    assert.is_nil(ep2:consume())
    assert(ev:watch('write'))
    assert.equal(assert(ep2:wait(1)), 2)

    -- test that return EEXIST if the fd is used in the other epoll
    assert(ep1:new_event():as_write(Sock:fd()))
    local ok, err, errnum = ev:renew(ep1)
    assert.is_false(ok)
    assert.equal(err, errno.EEXIST.message)
    assert.equal(errnum, errno.EEXIST.code)
    assert.is_true(ev:is_enabled())
end

function testcase.change_trigger()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_rdwr(Sock:fd()))
    for _, v in ipairs({
        'edge',
        'oneshot',
        'level',
    }) do
        -- test that return error if either side is watched
        assert(ev:watch('write') ~= nil)
        ev:unwatch('read')
        local oev, err, errnum = ev['as_' .. v](ev)
        assert.is_nil(oev)
        assert.equal(err, errno.EINPROGRESS.message)
        assert.equal(errnum, errno.EINPROGRESS.code)

        -- test that change the trigger if both sides are unwatched
        assert(ev:unwatch())
        assert.equal(ev['as_' .. v](ev), ev)
        assert.is_true(ev['is_' .. v](ev))
    end
end

function testcase.closed_fd()
    local ep = assert(epoll.new())
    local ev = ep:new_event()
    assert(ev:as_rdwr(Sock:fd()))
    assert(ev:unwatch('write'))
    Sock:close()

    -- test that return error if the fd is closed
    local ok, err, errnum = ev:watch('write')
    assert.is_false(ok)
    assert.equal(err, errno.EBADF.message)
    assert.equal(errnum, errno.EBADF.code)
    assert.is_true(ev:is_enabled())

    -- test that it can be unwatched
    assert.is_true(ev:unwatch('read'))
    assert.is_false(ev:is_enabled())
end
