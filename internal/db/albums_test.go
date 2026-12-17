package db_test

import (
	"context"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func TestDeleteAlbum_CascadesItems(t *testing.T) {
	q := dbtest.NewDB(t).Queries
	ctx := context.Background()

	user, err := q.CreateUser(ctx, db.CreateUserParams{
		Username: "founder", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	album, err := q.CreateAlbum(ctx, db.CreateAlbumParams{UserID: user.ID, Name: "Cascade"})
	if err != nil {
		t.Fatalf("CreateAlbum: %v", err)
	}
	for _, relPath := range []string{"a.jpg", "b.jpg"} {
		if _, err := q.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{AlbumID: album.ID, RelPath: relPath}); err != nil {
			t.Fatalf("AddPhotoToAlbum(%q): %v", relPath, err)
		}
	}

	if err := q.DeleteAlbum(ctx, db.DeleteAlbumParams{ID: album.ID, UserID: user.ID}); err != nil {
		t.Fatalf("DeleteAlbum: %v", err)
	}
	items, err := q.ListAlbumItems(ctx, album.ID)
	if err != nil {
		t.Fatalf("ListAlbumItems: %v", err)
	}
	if len(items) != 0 {
		t.Errorf("expected 0 items after cascade delete, got %d", len(items))
	}
}
