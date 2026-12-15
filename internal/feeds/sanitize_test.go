package feeds

import (
	"net/url"
	"strings"
	"testing"
)

func TestSanitizeEntryHTML_StripsXSSAndRewritesImages(t *testing.T) {
	base, err := url.Parse("https://blog.example/posts/2026/article")
	if err != nil {
		t.Fatal(err)
	}
	raw := `
		<style>body{display:none}</style>
		<script>alert('xss')</script>
		<iframe src="https://evil.example/frame"><p>hidden</p></iframe>
		<svg onload="alert(1)"><circle cx="10" cy="10" r="5"/></svg>
		<form action="https://evil.example"><input type="text"><button>Steal</button></form>
		<section class="wrapper" onclick="steal()">
			<h2 style="color:red" onmouseover="x()">Heading</h2>
			<p class="lead">Read <a href="/next?page=2" onclick="evil()" ping="https://track.example">next</a>,
			<a href="javascript:alert(1)">bad link</a>,
			and <a href="mailto:hi@blog.example">email</a>.</p>
			<img src="/assets/photo.jpg" srcset="https://track.example/2x.jpg 2x" alt="Photo" title="Pic" width="640" height="480" onerror="alert(2)" style="border:0">
			<img src="https://cdn.example/banner.png">
			<img src="/assets/photo.jpg" alt="Duplicate">
			<img src="data:image/png;base64,AAAA">
			<img src="javascript:alert(3)">
			<blockquote cite="/quote/src"><p>Quoted</p></blockquote>
			<table><thead><tr><th scope="col" colspan="2">H</th></tr></thead><tbody><tr><td>Cell</td></tr></tbody></table>
			<time datetime="2026-06-15">June 15</time>
		</section>`

	cleaned, imgs := sanitizeEntryHTML(raw, true, base)

	for _, forbidden := range []string{
		"<script", "<style", "<iframe", "<svg", "<form", "<input", "<button",
		"alert(", "steal(", "onclick", "onerror", "onload", "onmouseover",
		"style=", "srcset=", "ping=", "class=", "javascript:", "data:image",
		"src=", "hidden", "Steal", "display:none",
	} {
		if strings.Contains(cleaned, forbidden) {
			t.Fatalf("cleaned HTML still contains %q:\n%s", forbidden, cleaned)
		}
	}

	for _, expected := range []string{
		"<h2>Heading</h2>",
		`<a href="https://blog.example/next?page=2" rel="noopener noreferrer">next</a>`,
		"bad link",
		`<a href="mailto:hi@blog.example" rel="noopener noreferrer">email</a>`,
		`<blockquote cite="https://blog.example/quote/src"><p>Quoted</p></blockquote>`,
		`<th colspan="2" scope="col">H</th>`,
		`<time datetime="2026-06-15">June 15</time>`,
	} {
		if !strings.Contains(cleaned, expected) {
			t.Fatalf("cleaned HTML missing %q:\n%s", expected, cleaned)
		}
	}

	if len(imgs) != 2 {
		t.Fatalf("images = %+v, want 2 deduplicated images", imgs)
	}
	if imgs[0].OriginalURL != "https://blog.example/assets/photo.jpg" || len(imgs[0].Key) != 32 {
		t.Fatalf("img 0 = %+v", imgs[0])
	}
	if imgs[1].OriginalURL != "https://cdn.example/banner.png" || len(imgs[1].Key) != 32 {
		t.Fatalf("img 1 = %+v", imgs[1])
	}
	if !strings.Contains(cleaned, `data-quark-image="`+imgs[0].Key+`" alt="Photo" title="Pic" width="640" height="480"`) {
		t.Fatalf("rewritten img 0 missing expected attributes:\n%s", cleaned)
	}
	if !strings.Contains(cleaned, `data-quark-image="`+imgs[1].Key+`"`) {
		t.Fatalf("rewritten img 1 missing:\n%s", cleaned)
	}
}

func TestSanitizeEntryHTML_PlainTextAndInvalidDimensions(t *testing.T) {
	plain, imgs := sanitizeEntryHTML("<script>alert(1)</script>\n\nSecond & line", false, nil)
	if len(imgs) != 0 {
		t.Fatalf("plain text produced images: %+v", imgs)
	}
	want := "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p><p>Second &amp; line</p>"
	if plain != want {
		t.Fatalf("plain = %q, want %q", plain, want)
	}

	base, _ := url.Parse("https://user:secret@example.com/feed.xml?token=feed-token")
	sanitized, imgs := sanitizeEntryHTML(`<a href="#frag">frag</a> <img src="/a.png" width="100%" height="-5">`, true, base)
	if strings.Contains(sanitized, "secret") || strings.Contains(sanitized, "feed-token") || strings.Contains(sanitized, "width=") || strings.Contains(sanitized, "height=") {
		t.Fatalf("sanitized = %s", sanitized)
	}
	if len(imgs) != 1 || imgs[0].OriginalURL != "https://example.com/a.png" {
		t.Fatalf("imgs = %+v", imgs)
	}
}
