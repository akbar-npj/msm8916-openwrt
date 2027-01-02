package main

// The boot animation: runs from the first init script until the dashboards take over (or for two minutes at most).
// The three icons are real: they light up when the Wi-Fi network, the modem and the internet connection are there.

import (
	"image"
	"math"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var bootDone = "/tmp/ufi-lcd.up" // created by the dashboards when they start

type bootState struct{ wifi, modem, net bool }

func readBootState() (b bootState) {
	aps, _ := filepath.Glob("/sys/class/net/phy*-ap*/operstate")
	for _, p := range aps {
		b.wifi = b.wifi || readTrim(p) == "up"
	}
	q, _ := filepath.Glob("/dev/wwan*qmi*")
	b.modem = len(q) > 0
	b.net = defaultRoute(readTrim("/proc/net/route")) != ""
	return
}

// arc draws a quarter-turn wave of radius r around (cx, cy), opening to the right (dir 1) or left (dir -1).
func (c canvas) arc(cx, cy, r float64, dir float64, alpha float64) {
	for y := int(cy - r - 2); y <= int(cy+r+2); y++ {
		for x := int(cx - r - 2); x <= int(cx+r+2); x++ {
			dx, dy := (float64(x)-cx)*dir, float64(y)-cy
			if dx <= 0 || math.Abs(dy) > dx { // 45 degrees up and down
				continue
			}
			if cov := 1.6 - math.Abs(math.Hypot(dx, dy)-r); cov > 0 {
				c.blend(x, y, colWhite, byte(255*alpha*math.Min(cov, 1)))
			}
		}
	}
}

func renderBoot(t float64, b bootState, w, h int) *image.RGBA {
	c := newCanvas(w, h)
	for y := 0; y < h; y++ { // indigo to purple
		f := float64(y) / float64(h)
		mix := func(a, b uint8) uint8 { return uint8(float64(a) + (float64(b)-float64(a))*f) }
		col := colBlue
		col.R, col.G, col.B = mix(52, 104), mix(48, 44), mix(178, 176)
		c.fill(0, y, w, 1, col)
	}
	cx, cy := float64(w)/2, 32.0
	c.dot(w/2, int(cy), 4, colWhite)
	for i := 0; i < 3; i++ { // waves running outwards
		p := math.Mod(t/1.8+float64(i)/3, 1)
		a := math.Sin(math.Pi*p) * 0.95
		c.arc(cx, cy, 8+p*26, 1, a)
		c.arc(cx, cy, 8+p*26, -1, a)
	}
	c.textC(fontBig, w/2, 78, "UFI", colWhite)
	for i, s := range []struct {
		icon string
		on   bool
	}{{"wifi/14", b.wifi}, {"sim-card/14", b.modem}, {"globe/14", b.net}} {
		ic := lcdIcons[s.icon]
		x := w/2 + (i-1)*30 - ic.W/2
		for j := 0; j < ic.H; j++ {
			for k := 0; k < ic.W; k++ {
				a := int(ic.A[j*ic.W+k])
				if !s.on {
					a = a * 30 / 100
				}
				c.blend(x+k, 90+j, colWhite, byte(a))
			}
		}
	}
	// a light running along a thin bar
	const x0, bw = 24, 80
	pos := (1 - math.Cos(t*2*math.Pi/2.4)) / 2 * bw
	for i := 0; i < bw; i++ {
		a := 45 + 210*math.Max(0, 1-math.Abs(float64(i)-pos)/16)
		c.blend(x0+i, 114, colWhite, byte(a))
		c.blend(x0+i, 115, colWhite, byte(a))
	}
	return c.RGBA
}

// freeConsole takes the kernel's text console off the panel, so nothing writes over the pictures.
func freeConsole() {
	vts, _ := filepath.Glob("/sys/class/vtconsole/vtcon*")
	for _, v := range vts {
		if strings.Contains(readTrim(v+"/name"), "frame buffer") && readTrim(v+"/bind") == "1" {
			os.WriteFile(v+"/bind", []byte("0"), 0o644)
		}
	}
}

func bootLoop(scr *screen) {
	start, lit := time.Now(), false
	var st bootState
	var stAt time.Time
	for time.Since(start) < 2*time.Minute {
		if _, err := os.Stat(bootDone); err == nil {
			return
		}
		if time.Since(stAt) > time.Second {
			st, stAt = readBootState(), time.Now()
		}
		if scr.show(renderBoot(time.Since(start).Seconds(), st, scr.w, scr.h)) != nil {
			return
		}
		if !lit {
			light(true)
			lit = true
		}
		time.Sleep(110 * time.Millisecond)
	}
}
