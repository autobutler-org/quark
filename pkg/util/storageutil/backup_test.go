package storageutil_test

import (
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/stretchr/testify/assert"
)

func TestIsBackupPath(t *testing.T) {
	assert.True(t, storageutil.IsBackupPath("backups"))
	assert.True(t, storageutil.IsBackupPath("backups/"))
	assert.True(t, storageutil.IsBackupPath("/backups/2026-11-09 06.38/Quark (USB 90C82C65)/sample-12s.mp3"))
	assert.True(t, storageutil.IsBackupPath("./backups/run/a.jpg"))
	assert.True(t, storageutil.IsBackupPath("a/../backups/run/a.jpg"))

	assert.False(t, storageutil.IsBackupPath(""))
	assert.False(t, storageutil.IsBackupPath("."))
	assert.False(t, storageutil.IsBackupPath("backups2/a.mp3"))
	assert.False(t, storageutil.IsBackupPath("backups-old/a.mp3"))
	assert.False(t, storageutil.IsBackupPath("photos/backups/a.jpg"))
	assert.False(t, storageutil.IsBackupPath("../backups/a.jpg"))
}

func TestIsComputerBackupPath(t *testing.T) {
	assert.True(t, storageutil.IsComputerBackupPath("users/bob/Computer backup"))
	assert.True(t, storageutil.IsComputerBackupPath("/users/bob/Computer backup/"))
	assert.True(t, storageutil.IsComputerBackupPath("users/bob/Computer backup/laptop/Documents/invoice.pdf"))
	assert.True(t, storageutil.IsComputerBackupPath("./users/bob/Books/../Computer backup/laptop/a.mp3"))

	assert.False(t, storageutil.IsComputerBackupPath(""))
	assert.False(t, storageutil.IsComputerBackupPath("users/bob"))
	assert.False(t, storageutil.IsComputerBackupPath("Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("users/Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("groups/family/Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("users/bob/Documents/Computer backup/a.pdf"))
	assert.False(t, storageutil.IsComputerBackupPath("users/bob/Computer backup 2/a.pdf"))
}
