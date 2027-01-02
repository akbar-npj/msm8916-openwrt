package main

// GPS page. The modem has a receiver (ModemManager lists gps-raw and gps-nmea), but it draws power and a cold start
// takes minutes, so the page is not in the default list and the receiver is only on while the page is on screen and
// for a minute after: it is switched off again when nobody looks.

import (
	"encoding/json"
	"fmt"
	"math"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	lcdGPSPage  = 9
	gpsPoll     = 5 * time.Second
	gpsLinger   = 60 * time.Second // keep the receiver on this long after the page was left
	gpsFixLimit = 90 * time.Second // a position older than this is not shown as current
)

type lcdGPS struct {
	On        bool // the receiver is enabled
	Fix       bool
	Lat, Lon  float64
	Alt       float64 // metres, NaN when unknown
	Sats      int     // satellites used (NMEA GGA), -1 when unknown
	Quality   int     // GGA fix quality
	UTC       string
	Updated   time.Time
	Searching time.Time // since when the receiver has been looking
}

var (
	gpsMu  sync.Mutex
	gpsCur lcdGPS
)

func gpsState() lcdGPS {
	gpsMu.Lock()
	defer gpsMu.Unlock()
	g := gpsCur
	if g.Fix && time.Since(g.Updated) > gpsFixLimit {
		g.Fix = false
	}
	return g
}

type mmLocation struct {
	Modem struct {
		Location struct {
			GPS struct {
				NMEA []string `json:"nmea"`
				Lat  string   `json:"latitude"`
				Lon  string   `json:"longitude"`
				Alt  string   `json:"altitude"`
				UTC  string   `json:"utc"`
			} `json:"gps"`
		} `json:"location"`
	} `json:"modem"`
}

func gpsNum(s string) (float64, bool) {
	s = strings.TrimSpace(s)
	if s == "" || s == "--" {
		return 0, false
	}
	v, err := strconv.ParseFloat(s, 64)
	return v, err == nil && !math.IsNaN(v)
}

// parseGPS reads `mmcli --location-get -J`. A position counts only when the latitude and longitude are numbers;
// the satellites and the quality come from the last GGA sentence.
func parseGPS(txt string) (g lcdGPS, ok bool) {
	var m mmLocation
	if json.Unmarshal([]byte(txt), &m) != nil {
		return g, false
	}
	r := m.Modem.Location.GPS
	g.Sats, g.Alt = -1, math.NaN()
	if la, ok1 := gpsNum(r.Lat); ok1 {
		if lo, ok2 := gpsNum(r.Lon); ok2 {
			g.Lat, g.Lon, g.Fix = la, lo, true
		}
	}
	if a, ok1 := gpsNum(r.Alt); ok1 {
		g.Alt = a
	}
	g.UTC = strings.TrimSpace(r.UTC)
	for _, s := range m.Modem.Location.GPS.NMEA {
		for _, l := range strings.Split(s, "\n") {
			f := strings.Split(strings.TrimSpace(l), ",")
			if len(f) > 7 && (strings.HasSuffix(f[0], "GGA")) {
				if q, err := strconv.Atoi(f[6]); err == nil {
					g.Quality = q
				}
				if n, err := strconv.Atoi(f[7]); err == nil {
					g.Sats = n
				}
			}
		}
	}
	return g, true
}

// formatCoord shows 47.12345 N / 8.54321 E.
func formatCoord(v float64, pos, neg string) string {
	h := pos
	if v < 0 {
		h, v = neg, -v
	}
	return fmt.Sprintf("%.5f %s", v, h)
}

func gpsLoop() {
	var on bool
	var last, seen time.Time
	for {
		time.Sleep(time.Second)
		watchMu.Lock()
		viewing := time.Since(watched) < 3*time.Second && watchPg == lcdGPSPage
		watchMu.Unlock()
		if viewing {
			seen = time.Now()
		}
		want := !seen.IsZero() && time.Since(seen) < gpsLinger
		if want && !on {
			run(10*time.Second, "mmcli", "-m", "any", "--location-enable-gps-raw")
			run(10*time.Second, "mmcli", "-m", "any", "--location-enable-gps-nmea")
			run(10*time.Second, "mmcli", "-m", "any", "--location-set-gps-refresh-rate=5")
			on = true
			gpsMu.Lock()
			gpsCur = lcdGPS{On: true, Sats: -1, Alt: math.NaN(), Searching: time.Now()}
			gpsMu.Unlock()
			last = time.Time{}
		}
		if !want && on {
			run(10*time.Second, "mmcli", "-m", "any", "--location-disable-gps-nmea")
			run(10*time.Second, "mmcli", "-m", "any", "--location-disable-gps-raw")
			on = false
			gpsMu.Lock()
			gpsCur = lcdGPS{}
			gpsMu.Unlock()
		}
		if on && time.Since(last) >= gpsPoll {
			last = time.Now()
			if g, ok := parseGPS(run(8*time.Second, "mmcli", "-m", "any", "--location-get", "-J")); ok {
				gpsMu.Lock()
				g.On, g.Searching = true, gpsCur.Searching
				if g.Fix {
					g.Updated = time.Now()
				} else if gpsCur.Fix { // keep the last position for a while
					g.Lat, g.Lon, g.Alt, g.Updated, g.Fix = gpsCur.Lat, gpsCur.Lon, gpsCur.Alt, gpsCur.Updated, gpsCur.Fix
				}
				gpsCur = g
				gpsMu.Unlock()
			}
		}
	}
}

func (c canvas) gpsPage(g lcdGPS, w int) {
	col := colDim
	if g.Fix {
		col = colTeal
	}
	c.card(2, 2, w-4, 36, col)
	c.icon("location-dot/14", 6, 6, colWhite)
	c.text(fontSmall, 22, 16, "GPS", colWhite)
	if g.On && g.Sats >= 0 {
		c.textR(fontSmall, w-7, 16, fmt.Sprintf("%d sat", g.Sats), colWhiteDim)
	}
	status := "Receiver off"
	switch {
	case g.Fix:
		status = "Fix"
	case g.On:
		status = "Searching..."
	}
	c.text(fontMed, 7, 33, status, colWhite)
	if !g.Fix {
		c.card(2, 42, w-4, 40, colTile)
		hint := "starting...\nopen sky helps"
		if g.On {
			hint = fmt.Sprintf("%s\nfirst fix: minutes", sinceText(g.Searching))
		}
		for i, l := range strings.Split(hint, "\n") {
			c.textC(fontSmall, w/2, 58+i*14, l, colDim)
		}
		return
	}
	c.card(2, 42, w-4, 38, colBlue)
	c.text(fontMed, 7, 58, formatCoord(g.Lat, "N", "S"), colWhite)
	c.text(fontMed, 7, 75, formatCoord(g.Lon, "E", "W"), colWhite)
	alt := "-"
	if !math.IsNaN(g.Alt) {
		alt = fmt.Sprintf("%.0f m", g.Alt)
	}
	c.card(2, 84, 61, 34, colTile)
	c.textC(fontSmall, 2+61/2, 98, "altitude", colDim)
	c.textC(fontMed, 2+61/2, 113, alt, colFG)
	c.card(65, 84, 61, 34, colTile)
	c.textC(fontSmall, 65+61/2, 98, "updated", colDim)
	c.textC(fontMed, 65+61/2, 113, sinceText(g.Updated), colFG)
}

func sinceText(t time.Time) string {
	if t.IsZero() {
		return "-"
	}
	d := time.Since(t).Round(time.Second)
	if d < time.Minute {
		return fmt.Sprintf("%ds ago", int(d.Seconds()))
	}
	return fmt.Sprintf("%dm ago", int(d.Minutes()))
}
