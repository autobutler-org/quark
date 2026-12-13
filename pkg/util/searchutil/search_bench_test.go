package searchutil

import (
	"context"
	"fmt"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// BenchmarkSearch measures one content search over 2,000 indexed documents of
// about 2 KiB each, a large personal library: the baseline #1780 measured
// before memoizing searches in the client.
func BenchmarkSearch(b *testing.B) {
	sqlDB := dbtest.NewDB(b).Db
	ctx := context.Background()
	words := strings.Fields("quarterly budget meeting notes travel plans recipe garden invoice draft")
	for i := range 2000 {
		var text strings.Builder
		fmt.Fprintf(&text, "doc%04d ", i)
		for j := range 300 {
			text.WriteString(words[(i+j)%len(words)])
			text.WriteByte(' ')
		}
		if err := UpsertContent(ctx, sqlDB, "", fmt.Sprintf("docs/%04d.qdoc", i), text.String()); err != nil {
			b.Fatal(err)
		}
	}
	for name, query := range map[string]string{"common": "budget", "rare": "doc1234"} {
		b.Run(name, func(b *testing.B) {
			for b.Loop() {
				if _, err := Search(ctx, sqlDB, query, 0); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
