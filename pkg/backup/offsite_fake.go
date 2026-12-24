package backup

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"path"
	"strings"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// fakeKeysDir holds one file per key added to a fake repository, named by
// the SHA-256 of the key: the fake keeps no key in the clear either.
const fakeKeysDir = ResticRepoDir + "/keys"

func fakeKeyPath(phrase string) string {
	sum := sha256.Sum256([]byte(phrase))
	return path.Join(fakeKeysDir, hex.EncodeToString(sum[:]))
}

// AddKey records that phrase opens the fake repository on target.
func (f *FakeResticRunner) AddKey(ctx context.Context, target vfs.VFS, phrase string) error {
	if err := f.Init(ctx, target); err != nil {
		return err
	}
	if err := target.MkdirAll(ctx, fakeKeysDir); err != nil {
		return err
	}
	return target.Write(ctx, fakeKeyPath(phrase), strings.NewReader("key"), vfs.WriteOptions{})
}

// HasKey reports whether [FakeResticRunner.AddKey] was given phrase for the
// fake repository on target.
func (f *FakeResticRunner) HasKey(ctx context.Context, target vfs.VFS, phrase string) (bool, error) {
	_, err := target.Stat(ctx, fakeKeyPath(phrase))
	if errors.Is(err, vfs.ErrNotFound) {
		return false, nil
	}
	return err == nil, err
}
