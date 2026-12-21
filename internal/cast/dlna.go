package cast

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/html/charset"
	"golang.org/x/net/ipv4"
)

// Port is the UDP port a search is sent from and the TCP port a TV fetches
// photos on. It is fixed so a firewall can let both in
// (nix/modules/appliance.nix); a taken one falls back to any free port.
const Port = 41910

const (
	ssdpAddr       = "239.255.255.250:1900"
	rendererTarget = "urn:schemas-upnp-org:device:MediaRenderer:1"
	// searchWindow is how long TVs have to answer a search. They spread their
	// answers over the MX seconds it names, which is 2.
	searchWindow = 2500 * time.Millisecond
	// sendTimeout is how long one interface may take to send a search.
	sendTimeout = 50 * time.Millisecond
	// maxReplies bounds how many devices one search looks at.
	maxReplies = 64
	// maxTVResponse bounds what is read of any answer from a TV.
	maxTVResponse = 256 << 10
	maxNameRunes  = 80

	// photoFeatures describes a large JPEG to a TV, in the DLNA vocabulary.
	photoFeatures = "DLNA.ORG_PN=JPEG_LRG;DLNA.ORG_OP=01;DLNA.ORG_CI=1;DLNA.ORG_FLAGS=00f00000000000000000000000000000"
)

// tvClient talks to TVs. It follows no redirect, so a device cannot send the
// Quark on to another host.
var tvClient = &http.Client{
	Timeout:       4 * time.Second,
	Transport:     &http.Transport{Proxy: nil, DisableKeepAlives: true},
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

// TV is a DLNA media renderer on the home network that shows photos.
type TV struct {
	// ID is the device's own unique name.
	ID string
	// Name is what the device calls itself, such as "Living room TV".
	Name string

	host       string
	controlURL string
	service    string
}

// upnpService is one service in a device description.
type upnpService struct {
	Type       string `xml:"serviceType"`
	ControlURL string `xml:"controlURL"`
}

// upnpDevice is a device in a device description, with those inside it.
type upnpDevice struct {
	Name     string        `xml:"friendlyName"`
	UDN      string        `xml:"UDN"`
	Services []upnpService `xml:"serviceList>service"`
	Devices  []upnpDevice  `xml:"deviceList>device"`
}

// find returns the first service of the kind, such as "AVTransport", in d or a
// device inside it.
func (d upnpDevice) find(kind string) (upnpService, bool) {
	for _, s := range d.Services {
		if strings.Contains(s.Type, ":service:"+kind+":") {
			return s, true
		}
	}
	for _, inner := range d.Devices {
		if s, ok := inner.find(kind); ok {
			return s, true
		}
	}
	return upnpService{}, false
}

// Discover searches every home network interface for TVs, by name.
func Discover(ctx context.Context) ([]TV, error) {
	conn, err := net.ListenPacket("udp4", fmt.Sprintf(":%d", Port))
	if err != nil {
		if conn, err = net.ListenPacket("udp4", ":0"); err != nil {
			return nil, fmt.Errorf("open the search socket: %w", err)
		}
	}
	defer conn.Close()
	if err := sendSearch(conn); err != nil {
		return nil, err
	}
	if err := conn.SetReadDeadline(time.Now().Add(searchWindow)); err != nil {
		return nil, err
	}
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	return describeAll(ctx, readReplies(conn)), ctx.Err()
}

// sendSearch sends an SSDP search on each interface that is up, except
// loopback and point-to-point ones such as the tailnet: a TV is at home.
func sendSearch(conn net.PacketConn) error {
	group, err := net.ResolveUDPAddr("udp4", ssdpAddr)
	if err != nil {
		return err
	}
	interfaces, err := net.Interfaces()
	if err != nil {
		return fmt.Errorf("list network interfaces: %w", err)
	}
	message := []byte("M-SEARCH * HTTP/1.1\r\n" +
		"HOST: " + ssdpAddr + "\r\n" +
		"MAN: \"ssdp:discover\"\r\n" +
		"MX: 2\r\n" +
		"ST: " + rendererTarget + "\r\n\r\n")
	packet := ipv4.NewPacketConn(conn)
	_ = packet.SetMulticastTTL(2)
	// UDP may drop one, so each goes out twice.
	for range 2 {
		for _, iface := range interfaces {
			const want = net.FlagUp | net.FlagMulticast
			if iface.Flags&want != want || iface.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
				continue
			}
			// An interface with no IPv4 address refuses and one with a full
			// queue would block; the others still count.
			if packet.SetMulticastInterface(&iface) == nil &&
				packet.SetWriteDeadline(time.Now().Add(sendTimeout)) == nil {
				_, _ = packet.WriteTo(message, nil, group)
			}
		}
	}
	return nil
}

// readReplies collects the description URLs that devices answer a search with,
// until conn's read deadline. A URL counts only when it points back at the
// address that sent it, and that address is a local one, so an answer cannot
// make the Quark fetch from anywhere else.
func readReplies(conn net.PacketConn) []string {
	var locations []string
	buf := make([]byte, 4096)
	for len(locations) < maxReplies {
		n, from, err := conn.ReadFrom(buf)
		if err != nil {
			break
		}
		location := replyLocation(buf[:n], from)
		if location != "" && !slices.Contains(locations, location) {
			locations = append(locations, location)
		}
	}
	return locations
}

// replyLocation reads the description URL out of one search answer sent by
// from, or "" when it is not one to follow.
func replyLocation(reply []byte, from net.Addr) string {
	head, rest, _ := strings.Cut(string(reply), "\r\n")
	if !strings.HasPrefix(head, "HTTP/1.1 200") {
		return ""
	}
	location := ""
	for line := range strings.SplitSeq(rest, "\r\n") {
		if key, value, ok := strings.Cut(line, ":"); ok && strings.EqualFold(strings.TrimSpace(key), "location") {
			location = strings.TrimSpace(value)
		}
	}
	u, err := url.Parse(location)
	if err != nil || u.Scheme != "http" {
		return ""
	}
	sender, err := netip.ParseAddrPort(from.String())
	if err != nil {
		return ""
	}
	addr := sender.Addr().Unmap()
	if !addr.IsPrivate() && !addr.IsLinkLocalUnicast() && !addr.IsLoopback() {
		return ""
	}
	if u.Hostname() != addr.String() {
		return ""
	}
	return location
}

// describeAll asks each device what it is, all at once, and keeps those that
// show photos, sorted by name.
func describeAll(ctx context.Context, locations []string) []TV {
	found := make([]*TV, len(locations))
	var wg sync.WaitGroup
	for i, location := range locations {
		wg.Go(func() {
			if tv, err := describe(ctx, location); err == nil {
				found[i] = &tv
			}
		})
	}
	wg.Wait()
	tvs := []TV{}
	for _, tv := range found {
		if tv != nil && !slices.ContainsFunc(tvs, func(o TV) bool { return o.ID == tv.ID }) {
			tvs = append(tvs, *tv)
		}
	}
	slices.SortStableFunc(tvs, func(a, b TV) int {
		return strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name))
	})
	return tvs
}

// errNotATV is a device that cannot be told to show a photo.
var errNotATV = errors.New("the device does not show photos")

// describe reads the device description at location. A device with no
// AVTransport service, or one that says it takes no JPEG, such as a speaker,
// is errNotATV.
func describe(ctx context.Context, location string) (TV, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, location, nil)
	if err != nil {
		return TV{}, err
	}
	body, err := do(req)
	if err != nil {
		return TV{}, err
	}
	var root struct {
		URLBase string     `xml:"URLBase"`
		Device  upnpDevice `xml:"device"`
	}
	decoder := xml.NewDecoder(bytes.NewReader(body))
	decoder.CharsetReader = charset.NewReaderLabel
	if err := decoder.Decode(&root); err != nil {
		return TV{}, fmt.Errorf("read the device description: %w", err)
	}
	transport, ok := root.Device.find("AVTransport")
	if !ok || root.Device.UDN == "" {
		return TV{}, errNotATV
	}
	base, err := url.Parse(location)
	if err != nil {
		return TV{}, err
	}
	host := base.Hostname()
	if fromBody, err := url.Parse(strings.TrimSpace(root.URLBase)); err == nil && fromBody.Host != "" {
		base = fromBody
	}
	controlURL, err := onHost(base, transport.ControlURL, host)
	if err != nil {
		return TV{}, err
	}
	if manager, ok := root.Device.find("ConnectionManager"); ok {
		if u, err := onHost(base, manager.ControlURL, host); err == nil && !takesJPEG(ctx, u, manager.Type) {
			return TV{}, errNotATV
		}
	}
	name := []rune(strings.TrimSpace(root.Device.Name))
	if len(name) == 0 {
		name = []rune("TV")
	}
	return TV{
		ID:         root.Device.UDN,
		Name:       string(name[:min(len(name), maxNameRunes)]),
		host:       host,
		controlURL: controlURL,
		service:    transport.Type,
	}, nil
}

// onHost resolves ref against base and refuses a result on any host but host.
func onHost(base *url.URL, ref, host string) (string, error) {
	u, err := base.Parse(strings.TrimSpace(ref))
	if err != nil {
		return "", err
	}
	if u.Scheme != "http" || u.Hostname() != host {
		return "", fmt.Errorf("the device at %s names a service on another host", host)
	}
	return u.String(), nil
}

// takesJPEG asks a device which formats it takes. One that will not say gets
// the benefit of the doubt.
func takesJPEG(ctx context.Context, controlURL, service string) bool {
	body, err := call(ctx, controlURL, service, "GetProtocolInfo", "")
	if err != nil {
		return true
	}
	sink := strings.ToLower(string(body))
	return !strings.Contains(sink, "http-get:") ||
		strings.Contains(sink, "image/jpeg") ||
		strings.Contains(sink, "image/*") ||
		strings.Contains(sink, "http-get:*:*:")
}

// show puts the JPEG at photoURL on the TV.
func (tv TV) show(ctx context.Context, photoURL string) error {
	metadata := `<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/"` +
		` xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">` +
		`<item id="0" parentID="-1" restricted="1"><dc:title>Quark</dc:title>` +
		`<upnp:class>object.item.imageItem.photo</upnp:class>` +
		`<res protocolInfo="http-get:*:image/jpeg:` + photoFeatures + `">` + escape(photoURL) + `</res>` +
		`</item></DIDL-Lite>`
	_, err := call(ctx, tv.controlURL, tv.service, "SetAVTransportURI",
		"<InstanceID>0</InstanceID><CurrentURI>"+escape(photoURL)+"</CurrentURI>"+
			"<CurrentURIMetaData>"+escape(metadata)+"</CurrentURIMetaData>")
	if err != nil {
		return err
	}
	const play = "<InstanceID>0</InstanceID><Speed>1</Speed>"
	if _, err = call(ctx, tv.controlURL, tv.service, "Play", play); err == nil {
		return nil
	}
	// A TV still taking in the photo refuses to play it for a moment.
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(500 * time.Millisecond):
	}
	_, err = call(ctx, tv.controlURL, tv.service, "Play", play)
	return err
}

// stop takes the photo off the TV.
func (tv TV) stop(ctx context.Context) error {
	_, err := call(ctx, tv.controlURL, tv.service, "Stop", "<InstanceID>0</InstanceID>")
	return err
}

// call runs one UPnP action, args being its arguments as XML, and returns the
// answer's body.
func call(ctx context.Context, controlURL, service, action, args string) ([]byte, error) {
	service = escape(service)
	body := `<?xml version="1.0" encoding="utf-8"?>` +
		`<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"` +
		` s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>` +
		`<u:` + action + ` xmlns:u="` + service + `">` + args + `</u:` + action + `>` +
		`</s:Body></s:Envelope>`
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, controlURL, strings.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", `text/xml; charset="utf-8"`)
	req.Header.Set("SOAPACTION", `"`+service+`#`+action+`"`)
	return do(req)
}

// do sends req to a TV and returns the body of a 200 answer.
func do(req *http.Request) ([]byte, error) {
	resp, err := tvClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxTVResponse))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("the TV answered %s", resp.Status)
	}
	return body, nil
}

// escape makes text safe inside XML.
func escape(text string) string {
	var out strings.Builder
	_ = xml.EscapeText(&out, []byte(text))
	return out.String()
}
