//go:build linux

package system

import (
	"context"
	"errors"
	"fmt"

	"github.com/godbus/dbus/v5"
)

const (
	avahiDBusService         = "org.freedesktop.Avahi"
	avahiDBusServerPath      = dbus.ObjectPath("/")
	avahiDBusServerInterface = "org.freedesktop.Avahi.Server"
	avahiDBusGroupInterface  = "org.freedesktop.Avahi.EntryGroup"
)

type dbusAvahiWebDAVBus struct{}

func defaultAvahiWebDAVBus() AvahiWebDAVBus {
	return dbusAvahiWebDAVBus{}
}

// NewEntryGroup opens a dedicated system D-Bus connection and allocates an
// org.freedesktop.Avahi.EntryGroup with FlagNoAutoStart so Quark never blocks
// or auto-starts avahi-daemon when Avahi is absent or stopped. Keeping the
// private connection open for the lifetime of the EntryGroup keeps the mDNS
// registration alive in avahi-daemon; Close releases it cleanly on withdraw.
func (dbusAvahiWebDAVBus) NewEntryGroup(ctx context.Context) (AvahiEntryGroup, error) {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return nil, fmt.Errorf("connect system bus: %w", err)
	}
	server := conn.Object(avahiDBusService, avahiDBusServerPath)
	var groupPath dbus.ObjectPath
	if err := server.CallWithContext(ctx, avahiDBusServerInterface+".EntryGroupNew", dbus.FlagNoAutoStart).Store(&groupPath); err != nil {
		_ = conn.Close()
		return nil, err
	}
	return &dbusAvahiEntryGroup{
		conn:   conn,
		server: server,
		group:  conn.Object(avahiDBusService, groupPath),
	}, nil
}

type dbusAvahiEntryGroup struct {
	conn   *dbus.Conn
	server dbus.BusObject
	group  dbus.BusObject
}

func (g *dbusAvahiEntryGroup) HostName(ctx context.Context) (string, error) {
	var host string
	if err := g.server.CallWithContext(ctx, avahiDBusServerInterface+".GetHostName", dbus.FlagNoAutoStart).Store(&host); err != nil {
		return "", err
	}
	return host, nil
}

func (g *dbusAvahiEntryGroup) AlternativeServiceName(ctx context.Context, name string) (string, error) {
	var next string
	if err := g.server.CallWithContext(ctx, avahiDBusServerInterface+".GetAlternativeServiceName", dbus.FlagNoAutoStart, name).Store(&next); err != nil {
		return "", err
	}
	return next, nil
}

func (g *dbusAvahiEntryGroup) AddService(ctx context.Context, p AvahiAddServiceParams) error {
	return g.group.CallWithContext(
		ctx,
		avahiDBusGroupInterface+".AddService",
		dbus.FlagNoAutoStart,
		p.Interface,
		p.Protocol,
		p.Flags,
		p.Name,
		p.Type,
		p.Domain,
		p.Host,
		p.Port,
		p.TXT,
	).Err
}

func (g *dbusAvahiEntryGroup) Commit(ctx context.Context) error {
	return g.group.CallWithContext(ctx, avahiDBusGroupInterface+".Commit", dbus.FlagNoAutoStart).Err
}

func (g *dbusAvahiEntryGroup) Reset(ctx context.Context) error {
	return g.group.CallWithContext(ctx, avahiDBusGroupInterface+".Reset", dbus.FlagNoAutoStart).Err
}

func (g *dbusAvahiEntryGroup) Free(ctx context.Context) error {
	return g.group.CallWithContext(ctx, avahiDBusGroupInterface+".Free", dbus.FlagNoAutoStart).Err
}

func (g *dbusAvahiEntryGroup) Close() error {
	if g.conn == nil {
		return nil
	}
	return g.conn.Close()
}

func isPlatformAvahiCollision(err error) bool {
	var dbusErr dbus.Error
	return errors.As(err, &dbusErr) && dbusErr.Name == avahiCollisionError
}
