package main

// Incoming and running calls. ufi-voiced (with the kstick-voice patch) writes the current call to a small file and
// touches it twice a second, so watching for calls costs one stat() and works while the screen is off.

import (
	"encoding/json"
	"fmt"
	"image"
	"os"
	"time"
)

var callFile = "/tmp/ufivoice/call.json"

// Calls through imsd (VoLTE): written by ufi-call-state. ufi-voiced owns callFile and deletes it when the modem has no call.
var imsCallFile = "/tmp/ufi-call/call.json"

type callState struct {
	State  string `json:"state"`
	Number string `json:"number"`
	Since  int64  `json:"since"`
	Via    string `json:"-"` // "volte" (through imsd) or "cs" (the mobile network, after a fall back to 3G)
}

func (c callState) ringing() bool { return c.State == "ringing-in" || c.State == "waiting" }

func readCall(now time.Time) callState {
	for _, p := range []string{callFile, imsCallFile} {
		st, err := os.Stat(p)
		if err != nil || now.Sub(st.ModTime()) > 15*time.Second { // stale: the call manager is gone
			continue
		}
		var c callState
		b, _ := os.ReadFile(p)
		if json.Unmarshal(b, &c) == nil && c.State != "" {
			c.Via = "cs"
			if p == imsCallFile {
				c.Via = "volte"
			}
			return c
		}
	}
	return callState{}
}

func renderCall(d callState, now time.Time, w, h int) *image.RGBA {
	c := newCanvas(w, h)
	title, col := "In call", colBlue
	switch d.State {
	case "ringing-in":
		title, col = "Incoming call", colGreen
	case "waiting":
		title, col = "Call waiting", colOrange
	case "dialing", "ringing-out":
		title, col = "Calling...", colBlue
	case "held":
		title, col = "On hold", colWarn
	}
	c.card(2, 2, w-4, 30, col)
	c.textC(fitText(title, w-10, fontMed, fontSmall), w/2, 22, title, colWhite)
	num := firstNonEmpty(d.Number, "Unknown")
	f := fitText(num, w-6, fontBig, fontMed, fontSmall)
	c.textC(f, w/2, 68, num, colFG)
	via, vcol := "VoLTE", colGood
	if d.Via == "cs" {
		via, vcol = "mobile network", colWarn
		if t := shortTech(currentTech()); t != "" {
			via = "mobile network " + t
		}
	}
	c.textC(fontSmall, w/2, 84, via, vcol)
	if d.State == "active" {
		s := int(max(now.Unix()-d.Since, 0))
		c.textC(fontBig, w/2, 104, fmt.Sprintf("%d:%02d", s/60, s%60), colDim)
	} else if d.ringing() {
		c.textC(fontSmall, w/2, 96, "answer on the phone", colDim)
		c.textC(fontSmall, w/2, 111, "or headset", colDim)
	}
	return c.RGBA
}
