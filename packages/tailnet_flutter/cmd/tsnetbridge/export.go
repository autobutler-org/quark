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
func tailnet_start(stateDir, controlURL, authKey, hostname, upstream *C.char) C.int {
	port, _, err := Start(Config{
		StateDir:   goString(stateDir),
		ControlURL: goString(controlURL),
		AuthKey:    goString(authKey),
		Hostname:   goString(hostname),
		Upstream:   goString(upstream),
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
