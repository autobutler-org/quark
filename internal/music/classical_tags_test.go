package music

// cspell:ignore TCOM TSOC TIT1 GRP1 MVNM MVIN TPE3 TMCL TIPL IPLS TXXX UFID
// cspell:ignore COMPOSERSORT MOVEMENTNAME MOVEMENTNUMBER MOVEMENTTOTAL MOVEMENTCOUNT
// cspell:ignore MUSICBRAINZ WORKID RECORDINGID shwm soco Karajan Kleiber Mutter
// cspell:ignore Berliner Philharmoniker Wiener Zauberflöte Argerich Maisky
// cspell:ignore Prélude Mischa moto Philipp Pinnock Standage Andreas Holschneider
// cspell:ignore MBID MBIDs Xaver xfcssmayr Süssmayr Brendel Abbado Symphonie Böhm

import (
	"bytes"
	"reflect"
	"strings"
	"testing"
)

func id3v24(frames ...id3Frame) []byte {
	var body []byte
	for _, f := range frames {
		body = cat(body, []byte(f.id), syncsafe(len(f.data)), []byte{0, 0}, f.data)
	}
	return cat([]byte("ID3\x04\x00\x00"), syncsafe(len(body)), body)
}

func id3UTF8Frame(id string, values ...string) id3Frame {
	return id3Frame{id, cat([]byte{3}, []byte(strings.Join(values, "\x00")))}
}

func id3TXXX(desc string, values ...string) id3Frame {
	parts := append([]string{desc}, values...)
	return id3UTF8Frame("TXXX", parts...)
}

func mp4Freeform(name string, values ...string) []byte {
	children := [][]byte{
		atom("mean", be32(0), []byte("com.apple.iTunes")),
		atom("name", be32(0), []byte(name)),
	}
	for _, v := range values {
		children = append(children, dataAtom(1, []byte(v)))
	}
	return atom("----", children...)
}

func TestReadClassicalTags_FLACAndVorbisMultiValue(t *testing.T) {
	const mbWork = "a1b2c3d4-e5f6-4789-abcd-ef0123456789"
	// Pop FLAC with ARTIST and PERFORMER but NO COMPOSER must NOT fabricate a
	// composer (working around dhowden/tag metadataVorbis.Composer()).
	pop := readBytes(t, flacFile(44100, 44100, flacBlock(4, false, vorbisComment(
		"TITLE=Pop Song",
		"ARTIST=The Band",
		"PERFORMER=Lead Singer (vocals)",
		"GROUPING=Road Trip",
	))))
	if len(pop.Composers) != 0 {
		t.Fatalf("pop FLAC Composers = %v, want empty (must never copy ARTIST/PERFORMER)", pop.Composers)
	}
	if pop.Work != "" || pop.WorkSource != "" {
		t.Fatalf("pop FLAC Work = %q (source %q), want empty for non-work grouping", pop.Work, pop.WorkSource)
	}

	// Full classical FLAC with repeated keys, Picard numeric MOVEMENT, and roles.
	tags := readBytes(t, flacFile(441000, 44100, flacBlock(4, false, vorbisComment(
		"TITLE=I. Allegro con brio",
		"COMPOSER=Ludwig van Beethoven",
		"COMPOSERSORT=Beethoven, Ludwig van",
		"WORK=Symphony No. 5 in C minor, Op. 67",
		"MOVEMENTNAME=I. Allegro con brio",
		"MOVEMENT=1/4",
		"CONDUCTOR=Herbert von Karajan",
		"PERFORMER=Berliner Philharmoniker (orchestra)",
		"PERFORMER=Anne-Sophie Mutter (violin)",
		"PERFORMER=Yo-Yo Ma (cello)",
		"MUSICBRAINZ_WORKID="+strings.ToUpper(mbWork),
	))))
	if !reflect.DeepEqual(tags.Composers, []string{"Ludwig van Beethoven"}) {
		t.Errorf("Composers = %v", tags.Composers)
	}
	if tags.ComposerSort != "Beethoven, Ludwig van" {
		t.Errorf("ComposerSort = %q", tags.ComposerSort)
	}
	if tags.Work != "Symphony No. 5 in C minor, Op. 67" || tags.WorkSource != "work" {
		t.Errorf("Work = %q source=%q", tags.Work, tags.WorkSource)
	}
	if tags.MovementName != "I. Allegro con brio" || tags.MovementNo != 1 || tags.MovementTotal != 4 {
		t.Errorf("Movement = %q %d/%d", tags.MovementName, tags.MovementNo, tags.MovementTotal)
	}
	if !reflect.DeepEqual(tags.Conductors, []string{"Herbert von Karajan"}) {
		t.Errorf("Conductors = %v", tags.Conductors)
	}
	if !reflect.DeepEqual(tags.Ensembles, []string{"Berliner Philharmoniker"}) {
		t.Errorf("Ensembles = %v", tags.Ensembles)
	}
	wantSoloists := []ClassicalCredit{
		{Name: "Anne-Sophie Mutter", Instrument: "violin"},
		{Name: "Yo-Yo Ma", Instrument: "cello"},
	}
	if !reflect.DeepEqual(tags.Soloists, wantSoloists) {
		t.Errorf("Soloists = %+v, want %+v", tags.Soloists, wantSoloists)
	}
	if tags.MBWorkID != mbWork {
		t.Errorf("MBWorkID = %q, want %q", tags.MBWorkID, mbWork)
	}
	if tags.CatalogNo != "Op. 67" {
		t.Errorf("CatalogNo = %q, want Op. 67", tags.CatalogNo)
	}

	// Ogg Vorbis & Opus also use checkAndReadVorbisComment, including
	// non-numeric MOVEMENT treated as MovementName (Mp3tag/foobar2000).
	ogg := readBytes(t, oggVorbisFile(44100, 441000,
		"COMPOSER=Johann Sebastian Bach",
		"WORK=Cello Suite No. 1 in G major, BWV 1007",
		"MOVEMENT=Prélude",
		"MOVEMENTNUMBER=1",
		"MOVEMENTTOTAL=6",
		"SOLOIST=Mischa Maisky (cello)",
	))
	if ogg.MovementName != "Prélude" || ogg.MovementNo != 1 || ogg.MovementTotal != 6 || ogg.CatalogNo != "BWV 1007" {
		t.Errorf("Ogg classical tags = %+v", ogg)
	}
	opus := readBytes(t, opusFile(312, 48000*5,
		"COMPOSER=Wolfgang Amadeus Mozart",
		"WORK=Symphony No. 40 in G minor, K.550",
		"CONDUCTOR=Carlos Kleiber",
	))
	if !reflect.DeepEqual(opus.Composers, []string{"Wolfgang Amadeus Mozart"}) || opus.CatalogNo != "K. 550" {
		t.Errorf("Opus classical tags = %+v", opus)
	}
}

func TestReadClassicalTags_ID3v24AndID3v23(t *testing.T) {
	const mbWork = "11111111-2222-3333-4444-555555555555"
	const mbRec = "99999999-8888-7777-6666-555555555555"

	mp3v24 := cat(id3v24(
		id3UTF8Frame("TIT2", "II. Andante con moto"),
		id3UTF8Frame("TCOM", "Johann Sebastian Bach", "Carl Philipp Emanuel Bach"),
		id3UTF8Frame("TSOC", "Bach, Johann Sebastian"),
		id3TXXX("WORK", "Brandenburg Concerto No. 3, BWV 1048"),
		id3UTF8Frame("MVNM", "II. Adagio"),
		id3UTF8Frame("MVIN", "2/3"),
		id3UTF8Frame("TPE3", "Trevor Pinnock"),
		id3UTF8Frame("TMCL", "violin", "Simon Standage", "orchestra", "The English Concert"),
		id3UTF8Frame("TIPL", "producer", "Andreas Holschneider", "conductor", "Trevor Pinnock"),
		id3TXXX("MusicBrainz Work Id", mbWork),
		id3Frame{"UFID", cat([]byte("http://musicbrainz.org"), []byte{0}, []byte(mbRec))},
	), mp3Frames(4, 100))

	tags := readBytes(t, mp3v24)
	wantComposers := []string{"Johann Sebastian Bach", "Carl Philipp Emanuel Bach"}
	if !reflect.DeepEqual(tags.Composers, wantComposers) {
		t.Errorf("ID3v2.4 Composers = %v, want %v", tags.Composers, wantComposers)
	}
	if tags.ComposerSort != "Bach, Johann Sebastian" {
		t.Errorf("ComposerSort = %q", tags.ComposerSort)
	}
	if tags.Work != "Brandenburg Concerto No. 3, BWV 1048" || tags.WorkSource != "work" {
		t.Errorf("Work = %q source=%q", tags.Work, tags.WorkSource)
	}
	if tags.MovementName != "II. Adagio" || tags.MovementNo != 2 || tags.MovementTotal != 3 {
		t.Errorf("Movement = %q %d/%d", tags.MovementName, tags.MovementNo, tags.MovementTotal)
	}
	if !reflect.DeepEqual(tags.Conductors, []string{"Trevor Pinnock"}) {
		t.Errorf("Conductors = %v", tags.Conductors)
	}
	if !reflect.DeepEqual(tags.Ensembles, []string{"The English Concert"}) {
		t.Errorf("Ensembles = %v", tags.Ensembles)
	}
	if !reflect.DeepEqual(tags.Soloists, []ClassicalCredit{{Name: "Simon Standage", Instrument: "violin"}}) {
		t.Errorf("Soloists = %+v", tags.Soloists)
	}
	if tags.MBWorkID != mbWork || tags.MBRecordingID != mbRec {
		t.Errorf("MBIDs work=%q rec=%q", tags.MBWorkID, tags.MBRecordingID)
	}

	// ID3v2.3 with semicolon multi-value TCOM, IPLS role pairs, and TIT1 + MVNM grouping promotion.
	mp3v23 := cat(id3v23(
		id3Text("TIT2", "Allegro"),
		id3Text("TCOM", "Beethoven, Ludwig van; Franz Xaver S\xfcssmayr"),
		id3Text("TIT1", "Piano Sonata, Hob. XVI:52"),
		id3Text("MVNM", "I. Allegro"),
		id3Text("MVIN", "1/3"),
		id3Frame{"IPLS", cat([]byte{0}, []byte("conductor\x00Leonard Bernstein\x00orchestra\x00Wiener Philharmoniker"))},
		id3TXXX("MusicBrainz Work Id", "not-a-valid-uuid"),
	), mp3Frames(4, 100))
	v23 := readBytes(t, mp3v23)
	// Comma inside "Beethoven, Ludwig van" must NOT split!
	if !reflect.DeepEqual(v23.Composers, []string{"Beethoven, Ludwig van", "Franz Xaver Süssmayr"}) {
		t.Errorf("ID3v2.3 Composers = %v", v23.Composers)
	}
	if v23.Work != "Piano Sonata, Hob. XVI:52" || v23.WorkSource != "grouping" {
		t.Errorf("ID3v2.3 TIT1+MVNM Work = %q source=%q", v23.Work, v23.WorkSource)
	}
	if v23.CatalogNo != "Hob. XVI:52" {
		t.Errorf("CatalogNo = %q, want Hob. XVI:52", v23.CatalogNo)
	}
	if v23.MBWorkID != "" {
		t.Errorf("malformed MBWorkID = %q, want empty", v23.MBWorkID)
	}
	if !reflect.DeepEqual(v23.Conductors, []string{"Leonard Bernstein"}) || !reflect.DeepEqual(v23.Ensembles, []string{"Wiener Philharmoniker"}) {
		t.Errorf("IPLS conductors=%v ensembles=%v", v23.Conductors, v23.Ensembles)
	}
}

func TestReadClassicalTags_MP4AndWAVAndWMA(t *testing.T) {
	const mbWork = "22222222-3333-4444-5555-666666666666"
	m4a := readBytes(t, m4aFile(1000, 5000,
		textItem("\xa9nam", "III. Scherzo"),
		textItem("\xa9wrt", "Ludwig van Beethoven"),
		textItem("soco", "Beethoven, Ludwig van"),
		textItem("\xa9wrk", "Symphony No. 5 in C minor, Op. 67"),
		textItem("\xa9mvn", "III. Scherzo. Allegro"),
		atom("\xa9mvi", dataAtom(21, be16(3))),
		atom("\xa9mvc", dataAtom(21, be16(4))),
		atom("shwm", dataAtom(21, []byte{1})),
		textItem("\xa9con", "Carlos Kleiber"),
		mp4Freeform("ENSEMBLE", "Wiener Philharmoniker"),
		mp4Freeform("SOLOIST", "Martha Argerich (piano)"),
		mp4Freeform("MusicBrainz Work Id", mbWork),
	))
	if !reflect.DeepEqual(m4a.Composers, []string{"Ludwig van Beethoven"}) ||
		m4a.ComposerSort != "Beethoven, Ludwig van" ||
		m4a.Work != "Symphony No. 5 in C minor, Op. 67" ||
		m4a.MovementName != "III. Scherzo. Allegro" ||
		m4a.MovementNo != 3 || m4a.MovementTotal != 4 ||
		!reflect.DeepEqual(m4a.Conductors, []string{"Carlos Kleiber"}) ||
		!reflect.DeepEqual(m4a.Ensembles, []string{"Wiener Philharmoniker"}) ||
		!reflect.DeepEqual(m4a.Soloists, []ClassicalCredit{{Name: "Martha Argerich", Instrument: "piano"}}) ||
		m4a.MBWorkID != mbWork {
		t.Errorf("MP4 classical tags = %+v", m4a)
	}

	// WAV with embedded id3 chunk.
	wav := readBytes(t, wavFile(
		wavFmt(1000),
		riffChunk("data", make([]byte, 500)),
		riffChunk("id3 ", id3v24(
			id3UTF8Frame("TCOM", "Franz Schubert"),
			id3TXXX("WORK", "Piano Sonata in B-flat major, D. 960"),
			id3UTF8Frame("MVNM", "I. Molto moderato"),
			id3UTF8Frame("MVIN", "1/4"),
		)),
	))
	if !reflect.DeepEqual(wav.Composers, []string{"Franz Schubert"}) || wav.CatalogNo != "D. 960" || wav.MovementNo != 1 {
		t.Errorf("WAV classical tags = %+v", wav)
	}

	// WMA with extended descriptors.
	wma := readBytes(t, asfFile(
		asfFileProps(60_000_000, 3000),
		asfContent("Für Elise, WoO 59", "Alfred Brendel"),
		asfExtended(
			asfDescriptor{"WM/Composer", asfString, utf16z("Ludwig van Beethoven")},
			asfDescriptor{"WM/Conductor", asfString, utf16z("Claudio Abbado")},
			asfDescriptor{"WM/Ensemble", asfString, utf16z("Berliner Philharmoniker")},
			asfDescriptor{"MusicBrainz/Work Id", asfString, utf16z(mbWork)},
		),
	))
	if !reflect.DeepEqual(wma.Composers, []string{"Ludwig van Beethoven"}) || wma.CatalogNo != "WoO 59" || wma.MBWorkID != mbWork {
		t.Errorf("WMA classical tags = %+v", wma)
	}
}

func TestClassicalWorkAndRecordingKeys(t *testing.T) {
	// MusicBrainz Work ID unifies German and English spellings.
	const mb = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
	kGerman := computeWorkKey("Ludwig van Beethoven", "Symphonie Nr. 5 c-Moll, op. 67", mb)
	kEnglish := computeWorkKey("Beethoven", "Symphony No. 5 in C minor, Op. 67", mb)
	if kGerman != "mb:"+mb || kGerman != kEnglish {
		t.Fatalf("MB work keys mismatch: %q vs %q", kGerman, kEnglish)
	}

	// Without MBID, op.67 vs Op. 67 and leading composer prefix normalize identically.
	k1 := computeWorkKey("Ludwig van Beethoven", "Symphony No. 5 in C minor, Op.67", "")
	k2 := computeWorkKey("Ludwig van Beethoven", "Beethoven: Symphony No. 5 in C minor, Op. 67", "")
	if k1 == "" || k1 != k2 {
		t.Fatalf("normalized work keys should match: %q vs %q", k1, k2)
	}

	// Distinct works stay separate even with the same catalog prefix.
	kPiano := computeWorkKey("Ludwig van Beethoven", "Piano Sonata No. 1", "")
	kViolin := computeWorkKey("Ludwig van Beethoven", "Violin Sonata No. 1", "")
	if kPiano == kViolin {
		t.Fatalf("distinct works collided: %q", kPiano)
	}

	// Multi-disc opera in CD1/ and CD2/ stays in ONE recording!
	rDisc1 := computeRecordingKey("", "Music/Zauberflöte/CD1/01.flac", "Karl Böhm", "Die Zauberflöte", 1, k1, "Karl Böhm", "Berliner Philharmoniker", "")
	rDisc2 := computeRecordingKey("", "Music/Zauberflöte/CD2/01.flac", "Karl Böhm", "Die Zauberflöte", 2, k1, "Karl Böhm", "Berliner Philharmoniker", "")
	if rDisc1 == "" || rDisc1 != rDisc2 {
		t.Fatalf("multi-disc CD1/CD2 recordings split: %q vs %q", rDisc1, rDisc2)
	}

	// Different conductor on the same sampler album splits into separate recordings!
	rKarajan := computeRecordingKey("", "Music/Sampler/01.flac", "Various", "Classical Sampler", 1, k1, "Herbert von Karajan", "Berliner Philharmoniker", "")
	rBernstein := computeRecordingKey("", "Music/Sampler/02.flac", "Various", "Classical Sampler", 1, k1, "Leonard Bernstein", "Wiener Philharmoniker", "")
	if rKarajan == rBernstein {
		t.Fatalf("different performances on same album collided: %q", rKarajan)
	}
}

func TestClassicalTags_BoundedAgainstHostileFiles(t *testing.T) {
	// 100 repeated COMPOSER comments must cap cleanly at maxCreditsPerTrack.
	comments := make([]string, 0, 102)
	comments = append(comments, "TITLE=Huge Credits")
	for i := range 100 {
		comments = append(comments, "COMPOSER=Composer "+string(rune('A'+i%26))+string(rune('0'+i/26)))
	}
	raw := flacFile(44100, 44100, flacBlock(4, false, vorbisComment(comments...)))
	res, err := Read(ReadParams{File: bytes.NewReader(raw), Size: int64(len(raw))})
	if err != nil {
		t.Fatalf("Read: %v", err)
	}
	credits := buildTrackCredits(res.Tags)
	if len(credits) > maxCreditsPerTrack {
		t.Fatalf("credits = %d, want <= %d", len(credits), maxCreditsPerTrack)
	}
}
