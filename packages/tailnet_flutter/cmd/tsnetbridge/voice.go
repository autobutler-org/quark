package main

import (
	"bytes"
	"context"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

// voicePort is the UDP port the upstream takes the sound of voice rooms on
// (#5941), DefaultVoicePort in pkg/util/serverutil. The forwarder listens on
// the same number, because the upstream offers 127.0.0.1 with its own port.
const voicePort = 41911

const (
	// maxVoiceMappings caps the local ports carried at once. A call uses a few,
	// one for each connection and network interface.
	maxVoiceMappings = 32
	// maxPacket is the largest UDP payload there is.
	maxPacket = 65535
	// voiceErrorPause keeps a local socket that only fails, such as one iOS
	// took back, from spinning until it is closed.
	voiceErrorPause = 10 * time.Millisecond
)

// Variables so a test can shorten the wait and need not own the port.
var (
	// voiceIdle is how long a mapping lasts with no packet either way.
	voiceIdle = time.Minute
	// voiceListen is where the forwarder listens.
	voiceListen = net.JoinHostPort("127.0.0.1", strconv.Itoa(voicePort))
)

// OpenVoice starts copying UDP packets between voicePort on 127.0.0.1 and
// voicePort on the upstream. It fails without a running node, and does nothing
// when it is already open. It lasts until CloseVoice or until the node stops.
//
// Any app on the device can send to the socket. It reaches that one port and
// nothing else, and the upstream answers only what carries the credentials of
// someone it let into a room.
func OpenVoice() error {
	mu.Lock()
	defer mu.Unlock()
	if proxy == nil {
		return &codedError{codeVoiceFailed, errors.New("the node is not running")}
	}
	if voice != nil {
		return nil
	}
	ip, err := upstreamIP(upstream)
	if err != nil {
		return &codedError{codeVoiceFailed, err}
	}
	local, err := net.ListenPacket("udp4", voiceListen)
	if err != nil {
		return &codedError{codeVoicePortTaken, err}
	}
	voice = newVoiceForwarder(local.(*net.UDPConn), netip.AddrPortFrom(ip, voicePort), proxyDial)
	return nil
}

// CloseVoice ends what OpenVoice started. Closing a closed one is a no-op.
func CloseVoice() {
	mu.Lock()
	defer mu.Unlock()
	voice.close()
	voice = nil
}

// voiceForwarder copies packets between a local socket and one address behind
// the tunnel, with one connection through the tunnel for each local sender.
type voiceForwarder struct {
	local  *net.UDPConn
	target string
	dial   DialFunc
	ctx    context.Context
	cancel context.CancelFunc

	mu       sync.Mutex
	mappings map[netip.AddrPort]*voiceMapping
}

// voiceMapping is one local sender's connection.
type voiceMapping struct {
	// conn is nil until the dial is done. The forwarder's mu guards it.
	conn net.Conn
	// last is when a packet last went either way, in Unix nanoseconds.
	last atomic.Int64
}

func (m *voiceMapping) touch() { m.last.Store(time.Now().UnixNano()) }

func (m *voiceMapping) expires() time.Time { return time.Unix(0, m.last.Load()).Add(voiceIdle) }

func newVoiceForwarder(local *net.UDPConn, target netip.AddrPort, dial DialFunc) *voiceForwarder {
	ctx, cancel := context.WithCancel(context.Background())
	f := &voiceForwarder{
		local:    local,
		target:   target.String(),
		dial:     dial,
		ctx:      ctx,
		cancel:   cancel,
		mappings: map[netip.AddrPort]*voiceMapping{},
	}
	go f.serve()
	return f
}

// close stops the forwarder. A nil one is already stopped.
func (f *voiceForwarder) close() {
	if f == nil {
		return
	}
	f.cancel()
	_ = f.local.Close()
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, m := range f.mappings {
		if m.conn != nil {
			_ = m.conn.Close()
		}
	}
}

// serve sends each local packet on until the socket is closed.
func (f *voiceForwarder) serve() {
	buf := make([]byte, maxPacket)
	for {
		n, from, err := f.local.ReadFromUDPAddrPort(buf)
		if errors.Is(err, net.ErrClosed) {
			return
		}
		if err != nil {
			// Windows reports here that an earlier reply found nobody.
			time.Sleep(voiceErrorPause)
			continue
		}
		f.send(from, buf[:n])
	}
}

// send passes packet on from the local sender from. It drops one that arrives
// while its connection is being made, or from a new sender past the cap: the
// sender treats either as the loss UDP allows.
func (f *voiceForwarder) send(from netip.AddrPort, packet []byte) {
	f.mu.Lock()
	m := f.mappings[from]
	if m == nil {
		if len(f.mappings) < maxVoiceMappings {
			m = &voiceMapping{}
			m.touch()
			f.mappings[from] = m
			go f.carry(from, m, bytes.Clone(packet))
		}
		f.mu.Unlock()
		return
	}
	conn := m.conn
	f.mu.Unlock()
	if conn == nil {
		return
	}
	m.touch()
	_, _ = conn.Write(packet)
}

// carry connects from to the target, sends first, and copies what comes back
// until the mapping has been idle for voiceIdle or fails.
func (f *voiceForwarder) carry(from netip.AddrPort, m *voiceMapping, first []byte) {
	defer func() {
		f.mu.Lock()
		delete(f.mappings, from)
		f.mu.Unlock()
	}()
	ctx, cancel := context.WithTimeout(f.ctx, tunnelDialTimeout)
	conn, err := f.dial(ctx, "udp", f.target)
	cancel()
	if err != nil {
		return
	}
	defer conn.Close()
	_, _ = conn.Write(first)
	f.mu.Lock()
	m.conn = conn
	closed := f.ctx.Err() != nil
	f.mu.Unlock()
	if closed {
		return
	}
	buf := make([]byte, maxPacket)
	for {
		if err := conn.SetReadDeadline(m.expires()); err != nil {
			return
		}
		n, err := conn.Read(buf)
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() && time.Now().Before(m.expires()) {
				continue
			}
			return
		}
		m.touch()
		_, _ = f.local.WriteToUDPAddrPort(buf[:n], from)
	}
}
