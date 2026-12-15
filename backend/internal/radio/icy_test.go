package radio

import (
	"bytes"
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func buildICYStream(audioChunks [][]byte, metaint int, metaStrings []string) []byte {
	var out bytes.Buffer
	metaIdx := 0
	for i, chunk := range audioChunks {
		out.Write(chunk)
		if (i+1)*len(chunk)%metaint == 0 {
			meta := ""
			if metaIdx < len(metaStrings) {
				meta = metaStrings[metaIdx]
				metaIdx++
			}
			if meta == "" {
				out.WriteByte(0)
			} else {
				padLen := ((len(meta) + 15) / 16) * 16
				out.WriteByte(byte(padLen / 16))
				out.WriteString(meta)
				for k := len(meta); k < padLen; k++ {
					out.WriteByte(0)
				}
			}
		}
	}
	return out.Bytes()
}

func TestICYReaderStripsMetadataAndEmitsTitles(t *testing.T) {
	metaint := 8
	audio1 := []byte("AAAAAAAA")
	audio2 := []byte("BBBBBBBB")
	audio3 := []byte("CCCCCCCC")
	raw := buildICYStream(
		[][]byte{audio1, audio2, audio3},
		metaint,
		[]string{
			"StreamTitle='Miles Davis - So What';StreamUrl='';",
			"",
			"StreamTitle='Bill Evans - Waltz for Debby';",
		},
	)

	var titles []string
	r := newICYReader(io.NopCloser(bytes.NewReader(raw)), metaint, func(title string) {
		titles = append(titles, title)
	})
	defer r.Close()

	// Read in odd 5-byte chunks to exercise boundary crossing.
	var gotAudio bytes.Buffer
	buf := make([]byte, 5)
	for {
		n, err := r.Read(buf)
		if n > 0 {
			gotAudio.Write(buf[:n])
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatalf("unexpected read err: %v", err)
		}
	}

	if gotAudio.String() != "AAAAAAAABBBBBBBBCCCCCCCC" {
		t.Fatalf("audio corrupted by ICY blocks: %q", gotAudio.String())
	}
	if len(titles) != 2 || titles[0] != "Miles Davis - So What" || titles[1] != "Bill Evans - Waltz for Debby" {
		t.Fatalf("unexpected parsed titles: %+v", titles)
	}
}

func TestResolveStreamURLPlaylists(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/station.m3u":
			_, _ = w.Write([]byte("#EXTM3U\n#EXTINF:-1,Test\nhttps://stream.example.com/live.mp3\n"))
		case "/station.pls":
			_, _ = w.Write([]byte("[playlist]\nNumberOfEntries=1\nFile1=http://stream.example.com:8000/radio.aac\n"))
		case "/hls.m3u":
			_, _ = w.Write([]byte("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-STREAM-INF:BANDWIDTH=128000\nchunklist.m3u8\n"))
		default:
			http.NotFound(w, r)
		}
	}))
	defer ts.Close()

	ctx := context.Background()

	u1, isHLS, err := resolveStreamURL(ctx, ts.Client(), ts.URL+"/station.m3u")
	if err != nil || isHLS || u1 != "https://stream.example.com/live.mp3" {
		t.Fatalf("m3u resolve failed: url=%q hls=%v err=%v", u1, isHLS, err)
	}

	u2, isHLS, err := resolveStreamURL(ctx, ts.Client(), ts.URL+"/station.pls")
	if err != nil || isHLS || u2 != "http://stream.example.com:8000/radio.aac" {
		t.Fatalf("pls resolve failed: url=%q hls=%v err=%v", u2, isHLS, err)
	}

	u3, isHLS, err := resolveStreamURL(ctx, ts.Client(), ts.URL+"/hls.m3u")
	if err != nil || !isHLS || !strings.HasSuffix(u3, "/hls.m3u") {
		t.Fatalf("hls resolve failed: url=%q hls=%v err=%v", u3, isHLS, err)
	}

	_, isHLS4, err := resolveStreamURL(ctx, ts.Client(), ts.URL+"/live.m3u8")
	if err != nil || !isHLS4 {
		t.Fatalf("direct m3u8 detection failed: hls=%v err=%v", isHLS4, err)
	}
}
