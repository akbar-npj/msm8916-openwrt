package main

// Helpers taken unchanged from kstick-router (MIT), plus LTE band 7.

import (
	"fmt"
	"strings"

	"rsc.io/qr"
)

func lteBand(earfcn int) (band int, mhz float64) {
	for _, b := range []struct {
		band       int
		fLow       float64
		nOff, nMax int
	}{
		{1, 2110, 0, 599}, {3, 1805, 1200, 1949}, {5, 869, 2400, 2649}, {7, 2620, 2750, 3449}, {8, 925, 3450, 3799}, {20, 791, 6150, 6449},
		{28, 758, 9210, 9659}, {38, 2570, 37750, 38249}, {40, 2300, 38650, 39649}, {41, 2496, 39650, 41589},
	} {
		if earfcn >= b.nOff && earfcn <= b.nMax {
			return b.band, b.fLow + 0.1*float64(earfcn-b.nOff)
		}
	}
	return 0, 0
}

func taDistanceM(taUs int) int {
	if taUs < 0 {
		return -1
	}
	return taUs * 150 // c × t / 2
}

func fmtDist(m int) string {
	switch {
	case m < 1000:
		return fmt.Sprintf("%dm", m)
	case m < 10000:
		return fmt.Sprintf("%.1fkm", float64(m)/1000)
	}
	return fmt.Sprintf("%dkm", (m+500)/1000)
}

func wifiQRCode(text string) *qr.Code {
	var best *qr.Code
	for _, lvl := range []qr.Level{qr.M, qr.L} {
		if c, err := qr.Encode(text, lvl); err == nil && (best == nil || c.Size < best.Size) {
			best = c
		}
	}
	return best
}

func wifiQRText(ssid, psk, keyMgmt string, hidden bool) string {
	esc := strings.NewReplacer(`\`, `\\`, `;`, `\;`, `,`, `\,`, `:`, `\:`, `"`, `\"`)
	var b strings.Builder
	b.WriteString("WIFI:")
	switch {
	case keyMgmt == "" || keyMgmt == "none" && psk == "":
		b.WriteString("T:nopass;")
	default: // wpa-psk, sae (WPA3) and transition modes all join as "WPA"
		b.WriteString("T:WPA;")
	}
	b.WriteString("S:" + esc.Replace(ssid) + ";")
	if keyMgmt != "" && psk != "" {
		b.WriteString("P:" + esc.Replace(psk) + ";")
	}
	if hidden {
		b.WriteString("H:true;")
	}
	b.WriteString(";")
	return b.String()
}

func signalQuality(kind string, v float64) int {
	var th [3]float64 // excellent, good, fair
	switch kind {
	case "rsrp":
		th = [3]float64{-80, -90, -100}
	case "snr":
		th = [3]float64{20, 13, 0}
	case "rsrq":
		th = [3]float64{-10, -15, -20}
	default:
		return -1
	}
	for i, t := range th {
		if v >= t {
			return 3 - i
		}
	}
	return 0
}

var qualityName = []string{"poor", "fair", "good", "excellent"}
