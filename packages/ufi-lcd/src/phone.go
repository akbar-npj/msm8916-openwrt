package main

// The "Phone" dashboard (VoLTE state and messages) and the new-message pop-up.

import (
	"image"
	"image/color"
	"strconv"
	"time"
)

const lcdPhonePage = 8

// offLTE: the modem is on 3G or 2G. IMS stays registered over the data session, but a call then goes the circuit-switched
// way (the network pulls the phone down to 3G for it) and nothing on the panel may claim VoLTE.
func offLTE(tech string) bool { return tech != "" && shortTech(tech) != "4G" }

func currentTech() string {
	modemMu.Lock()
	defer modemMu.Unlock()
	return modemCur.tech
}

// imsState: "registered" (imsd up, registered on IMS, modem on LTE), "fallback" (registered but the modem is on 3G or 2G),
// "searching" (imsd up, not registered yet) or "off".
func imsState() string {
	switch {
	case !imsdRunning() && !modemIMSRegistered():
		return "off"
	case readVoLTE():
		if offLTE(currentTech()) {
			return "fallback"
		}
		return "registered"
	}
	return "searching"
}

func abs(v int) int {
	if v < 0 {
		return -v
	}
	return v
}

// line draws a 1 px line (Bresenham).
func (c canvas) line(x0, y0, x1, y1 int, col color.RGBA) {
	dx, dy := abs(x1-x0), -abs(y1-y0)
	sx, sy := 1, 1
	if x0 > x1 {
		sx = -1
	}
	if y0 > y1 {
		sy = -1
	}
	err := dx + dy
	for {
		c.blend(x0, y0, col, 255)
		if x0 == x1 && y0 == y1 {
			return
		}
		e2 := 2 * err
		if e2 >= dy {
			err += dy
			x0 += sx
		}
		if e2 <= dx {
			err += dx
			y0 += sy
		}
	}
}

// envelope: an outlined letter, w x h.
func (c canvas) envelope(x, y, w, h int, col color.RGBA) {
	c.fill(x, y, w, 1, col)
	c.fill(x, y+h-1, w, 1, col)
	c.fill(x, y, 1, h, col)
	c.fill(x+w-1, y, 1, h, col)
	mid := x + w/2
	c.line(x, y, mid, y+h*55/100, col)
	c.line(x+w-1, y, mid, y+h*55/100, col)
}

func clip(f *smoothFont, s string, w int) string {
	s = translit(s)
	for len(s) > 1 && f.width(s) > w {
		s = s[:len(s)-1]
	}
	return s
}

// phonePage: VoLTE card on top, messages below.
func (c canvas) phonePage(d lcdData, w int) {
	col, word := colGreen, "Registered"
	switch d.IMS {
	case "searching":
		col, word = colWarn, "Registering..."
	case "off":
		col, word = colDim, "Off"
	case "fallback":
		col, word = colWarn, "On "+shortTech(d.Tech)+": CS calls"
	}
	c.card(2, 19, w-4, 40, col)
	c.text(fontBig, 8, 42, "VoLTE", colWhite)
	c.dot(11, 51, 3, colWhite)
	c.text(fontSmall, 18, 55, word, colWhiteDim)
	if t := shortTech(d.Tech); t != "" {
		c.roundRect(w-40, 25, 32, 15, colWhiteDim)
		c.textC(fontSmall, w-24, 36, t, col)
	}

	c.card(2, 63, w-4, 56, colBlue)
	c.envelope(8, 69, 20, 14, colWhite)
	c.text(fontSmall, 33, 80, "Messages", colWhiteDim)
	c.textR(fontBig, w-8, 82, strconv.Itoa(d.SMSTotal), colWhite)
	if d.SMSTotal == 0 {
		c.text(fontSmall, 8, 104, "No messages yet", colWhiteDim)
		return
	}
	m := d.SMSLast
	c.text(fontSmall, 8, 99, clip(fontSmall, m.From, w-60), colWhite)
	c.textR(fontSmall, w-8, 99, m.At.In(d.Now.Location()).Format("15:04"), colWhiteDim)
	if lines := wrapText(fontSmall, m.Text, w-16, 1); len(lines) > 0 {
		c.text(fontSmall, 8, 112, lines[0], colWhiteDim)
	}
}

// renderSMS: the pop-up for a new message.
func renderSMS(m sms, now time.Time, w, h int) *image.RGBA {
	c := newCanvas(w, h)
	c.card(2, 2, w-4, 30, colBlue)
	c.envelope(8, 11, 20, 14, colWhite)
	c.text(fitText("New message", w-40, fontMed, fontSmall), 34, 22, "New message", colWhite)
	from := firstNonEmpty(translit(m.From), "Unknown")
	c.textC(fitText(from, w-6, fontBig, fontMed, fontSmall), w/2, 52, from, colFG)
	c.textC(fontSmall, w/2, 65, m.At.In(now.Location()).Format("15:04  02 Jan"), colDim)
	y := 80
	for _, l := range wrapText(fontSmall, m.Text, w-12, 3) {
		c.text(fontSmall, 6, y, l, colFG)
		y += fontSmall.H + 1
	}
	c.textC(fontSmall, w/2, h-6, "press to close", colDim)
	return c.RGBA
}
