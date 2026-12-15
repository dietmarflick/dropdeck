package radio

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func TestClientSearchCountryVsInternational(t *testing.T) {
	var lastCountryParam atomic.Value
	var searchCalls atomic.Int32

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/json/stations/search" {
			http.NotFound(w, r)
			return
		}
		searchCalls.Add(1)
		q := r.URL.Query()
		lastCountryParam.Store(q.Get("countrycode"))

		var stations []rbStation
		switch {
		case q.Get("countrycode") == "DE" && q.Get("name") == "jazz":
			stations = []rbStation{
				{
					StationUUID: "de-1",
					Name:        "Berlin Jazz FM",
					URLResolved: "https://stream.example.de/jazz.mp3",
					Country:     "Germany",
					CountryCode: "DE",
					Codec:       "MP3",
					Bitrate:     128,
					ClickCount:  500,
				},
			}
		case q.Get("countrycode") == "DE" && q.Get("tag") == "jazz":
			stations = []rbStation{
				{
					StationUUID: "de-1", // duplicate of name result
					Name:        "Berlin Jazz FM",
					URLResolved: "https://stream.example.de/jazz.mp3",
					CountryCode: "DE",
					ClickCount:  500,
				},
				{
					StationUUID: "de-2",
					Name:        "Munich Smooth",
					URL:         "https://stream.example.de/smooth.aac",
					Country:     "Germany",
					CountryCode: "DE",
					Tags:        "jazz,lounge",
					Codec:       "AAC",
					Bitrate:     192,
					ClickCount:  900,
				},
				{
					StationUUID: "de-bad",
					Name:        "Broken Station",
					URL:         "ftp://invalid.example.com/stream",
				},
			}
		case q.Get("countrycode") == "" && q.Get("name") == "":
			stations = []rbStation{
				{
					StationUUID: "intl-1",
					Name:        "Global News",
					URLResolved: "https://intl.example.com/news.mp3",
					Country:     "United Kingdom",
					CountryCode: "GB",
					ClickCount:  2000,
				},
			}
		}

		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(stations)
	}))
	defer ts.Close()

	client := NewClient(ts.URL, ts.Client())
	ctx := context.Background()

	// Country search merges name + tag, deduplicates, drops invalid URLs, sorts by clickcount desc.
	res, err := client.Search(ctx, SearchOptions{
		Query:       "jazz",
		Scope:       "country",
		CountryCode: "de",
		Limit:       20,
	})
	if err != nil {
		t.Fatalf("Search country: %v", err)
	}
	if len(res) != 2 {
		t.Fatalf("expected 2 merged valid stations, got %d (%+v)", len(res), res)
	}
	if res[0].StationUUID != "de-2" || res[1].StationUUID != "de-1" {
		t.Fatalf("expected clickcount desc order [de-2, de-1], got %+v", res)
	}

	// International empty query omits countrycode and returns global top-clicked.
	intlRes, err := client.Search(ctx, SearchOptions{
		Query:       "",
		Scope:       "international",
		CountryCode: "DE",
		Limit:       10,
	})
	if err != nil {
		t.Fatalf("Search international: %v", err)
	}
	if got := lastCountryParam.Load(); got != "" {
		t.Fatalf("expected empty countrycode for international scope, got %q", got)
	}
	if len(intlRes) != 1 || intlRes[0].StationUUID != "intl-1" {
		t.Fatalf("unexpected international results: %+v", intlRes)
	}
}

func TestClientListCountriesCached(t *testing.T) {
	var hits atomic.Int32
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.Path, "/json/countries") {
			http.NotFound(w, r)
			return
		}
		hits.Add(1)
		_ = json.NewEncoder(w).Encode([]rbCountry{
			{Name: "Germany", ISO3166_1: "DE", StationCount: 5000},
			{Name: "Austria", ISO3166_1: "at", StationCount: 400},
			{Name: "EmptyLand", ISO3166_1: "XX", StationCount: 0},
			{Name: "BadCode", ISO3166_1: "USA", StationCount: 10},
		})
	}))
	defer ts.Close()

	client := NewClient(ts.URL, ts.Client())
	c1, err := client.ListCountries(context.Background())
	if err != nil {
		t.Fatalf("ListCountries 1: %v", err)
	}
	if len(c1) != 2 || c1[0].Code != "DE" || c1[1].Code != "AT" {
		t.Fatalf("unexpected filtered countries: %+v", c1)
	}

	c2, err := client.ListCountries(context.Background())
	if err != nil {
		t.Fatalf("ListCountries 2: %v", err)
	}
	if len(c2) != 2 || hits.Load() != 1 {
		t.Fatalf("expected cached countries (hits=1), got hits=%d len=%d", hits.Load(), len(c2))
	}
}
