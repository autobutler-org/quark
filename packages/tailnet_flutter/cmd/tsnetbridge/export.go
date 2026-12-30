package main

// #include <stdlib.h>
import "C"

import "unsafe"

func goString(p *C.char) string {
	if p == nil {
		return ""
	}
	return C.GoString(p)
}

//export tailnet_start
func tailnet_start(stateDir, controlURL, authKey, hostname, upstream, certSha256 *C.char) C.int {
	return start(false, stateDir, controlURL, authKey, hostname, upstream, certSha256)
}

// tailnet_start_background is tailnet_start for a background run (#5566). The
// app's own tailnet_start takes over from the node it starts, and
// tailnet_stop_background ends it.
//
//export tailnet_start_background
func tailnet_start_background(stateDir, controlURL, authKey, hostname, upstream, certSha256 *C.char) C.int {
	return start(true, stateDir, controlURL, authKey, hostname, upstream, certSha256)
}

func start(background bool, stateDir, controlURL, authKey, hostname, upstream, certSha256 *C.char) C.int {
	port, _, err := Start(Config{
		StateDir:   goString(stateDir),
		ControlURL: goString(controlURL),
		AuthKey:    goString(authKey),
		Hostname:   goString(hostname),
		Upstream:   goString(upstream),
		CertSHA256: goString(certSha256),
		Background: background,
	})
	if err != nil {
		return -1
	}
	return C.int(port)
}

// tailnet_token returns the token the proxy asks for in
// X-Tailnet-Proxy-Token, empty when it is stopped. Free it with
// tailnet_free.
//
//export tailnet_token
func tailnet_token() *C.char {
	return C.CString(Token())
}

//export tailnet_stop
func tailnet_stop() {
	_ = Stop()
}

// tailnet_stop_background stops the node, or the start going on, only when a
// background run began it. It returns once that node is gone.
//
//export tailnet_stop_background
func tailnet_stop_background() {
	StopBackground()
}

// tailnet_voice_open copies UDP packets between the upstream's voice port and
// the same port on 127.0.0.1 until tailnet_voice_close or a stop (#5941). It
// returns an empty string, or the code of what went wrong. Free it with
// tailnet_free.
//
//export tailnet_voice_open
func tailnet_voice_open() *C.char {
	if err := OpenVoice(); err != nil {
		return C.CString(errorCode(err))
	}
	return C.CString("")
}

//export tailnet_voice_close
func tailnet_voice_close() {
	CloseVoice()
}

//export tailnet_status
func tailnet_status() *C.char {
	return C.CString(statusJSON())
}

//export tailnet_free
func tailnet_free(p *C.char) {
	C.free(unsafe.Pointer(p))
}

// tailnet_peer_status returns the upstream peer's current path (direct or
// relayed), recent path changes, and recent request timings, as JSON
// (#3883). It holds no keys, tokens or full addresses. Free it with
// tailnet_free.
//
//export tailnet_peer_status
func tailnet_peer_status() *C.char {
	return C.CString(peerStatusJSON())
}

// tailnet_ping pings the upstream count times inside the tunnel and over
// TCP through it, and returns the round-trip times and the path as JSON
// (#3883). It blocks for up to a few seconds per ping. Free the result with
// tailnet_free.
//
//export tailnet_ping
func tailnet_ping(count C.int) *C.char {
	return C.CString(pingJSON(int(count)))
}
