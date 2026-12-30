package voice

import (
	"context"
	"errors"
	"net"
	"slices"
	"time"
)

// lookupTimeout is how long a join waits for the public address's name.
const lookupTimeout = 2 * time.Second

// publicAddress is the IPv4 address callers outside use, looked up now, or ""
// when none is set. IPv6 is left out: it needs no address translation, so
// LiveKit already offers the address on this machine's interface.
//
// An address this machine holds is an error. LiveKit offers those already, and
// naming one twice can cost that interface its place in the call. A private
// address held by another machine is fine: it is the Docker host's when Quark
// is on a bridge network.
func (s *Server) publicAddress() (string, error) {
	if s.address == "" {
		return "", nil
	}
	ctx, cancel := context.WithTimeout(s.ctx, lookupTimeout)
	defer cancel()
	found, err := s.lookup(ctx, "ip4", s.address)
	if err != nil {
		return "", err
	}
	interfaces, err := net.InterfaceAddrs()
	if err != nil {
		return "", err
	}
	for _, addr := range found {
		addr = addr.Unmap()
		held := slices.ContainsFunc(interfaces, func(own net.Addr) bool {
			ipnet, ok := own.(*net.IPNet)
			return ok && ipnet.IP.Equal(addr.AsSlice())
		})
		if addr.Is4() && !held && addr.IsGlobalUnicast() {
			return addr.String(), nil
		}
	}
	return "", errors.New("it leads to this machine's own address or to none a caller can use")
}
