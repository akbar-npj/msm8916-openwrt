package main

// Where the dashboards get their data on OpenWrt: sysfs/procfs, uci, iw, mmcli and qmicli. Everything here is
// read-only, and nothing is polled while the screen is off.

import (
	"bufio"
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image/color"
	"log"
	"math"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"rsc.io/qr"
)

type lteCell struct {
	TAC, CI, PCI   int64 // -1 unknown
	EARFCN         int
	TimingAdvanceU int
}

type lcdCellState struct {
	Tech       string // access technology of the modem (to say "on 3G" instead of "no service")
	Have       bool
	Serving    lteCell
	Neighbours int
}

type lcdWifiState struct {
	SSID string
	Code *qr.Code
}

type lcdAQIState struct {
	City             string
	AQI              int
	PM25, PM10       float64
	SubPM25, SubPM10 int
	At               time.Time
	Err              string
}

type lcdData struct {
	GPS                                         lcdGPS
	Operator, Tech, Uplink, State, Registration string
	Present                                     bool
	Signal                                      int
	RSRP, RSRQ, SNR                             float64
	BattPct                                     int
	VoLTE                                       bool   // registered on IMS through imsd
	IMS                                         string // "registered", "searching" or "off" (imsd)
	SMSTotal                                    int
	SMSLast                                     sms
	Charging, OnUSB                             bool
	TempC                                       float64
	DownBps, UpBps                              float64
	LANIP, WANIP                                string
	Clients                                     int
	CPUPct                                      float64
	MemUsed, MemTotal, DiskUsed, DiskTotal      uint64
	CPUMHz, CPUMaxMHz, CPUThermalMHz            int
	Wifi                                        lcdWifiState
	AQI                                         lcdAQIState
	Cell                                        lcdCellState
	Now                                         time.Time
}

func readTrim(p string) string {
	b, err := os.ReadFile(p)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func firstNonEmpty(s ...string) string {
	for _, v := range s {
		if v != "" {
			return v
		}
	}
	return ""
}

func run(timeout time.Duration, name string, args ...string) string {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	out, err := exec.CommandContext(ctx, name, args...).Output()
	if err != nil {
		return ""
	}
	return string(out)
}

func uciGet(key, def string) string {
	if v := strings.TrimSpace(run(3*time.Second, "uci", "-q", "get", key)); v != "" {
		return v
	}
	return def
}

func uciInt(key string, def, lo, hi int) int {
	v, err := strconv.Atoi(uciGet(key, ""))
	if err != nil || v < lo || v > hi {
		return def
	}
	return v
}

// ---- modem: polled in the background, only while the screen is on

type modemState struct {
	present                    bool
	operator, tech, state, reg string
	signal                     int
	rsrp, rsrq, snr            float64
	cell                       lcdCellState
}

func noModem() modemState {
	return modemState{signal: -1, rsrp: math.NaN(), rsrq: math.NaN(), snr: math.NaN()}
}

var (
	modemMu  sync.Mutex
	modemCur = noModem()
	watchMu  sync.Mutex
	watched  time.Time // the screen was last on
	watchPg  int
)

func parseMM(out string) (modemState, bool) {
	m := noModem()
	var r struct {
		Modem struct {
			Generic struct {
				State  string   `json:"state"`
				Tech   []string `json:"access-technologies"`
				Signal struct {
					Value string `json:"value"`
				} `json:"signal-quality"`
			} `json:"generic"`
			GPP struct {
				Operator string `json:"operator-name"`
				Reg      string `json:"registration-state"`
			} `json:"3gpp"`
		} `json:"modem"`
	}
	if json.Unmarshal([]byte(out), &r) != nil {
		return m, false
	}
	clean := func(s string) string {
		if s == "--" {
			return ""
		}
		return s
	}
	g := r.Modem.Generic
	m.present = true
	m.state, m.tech = clean(g.State), strings.Join(g.Tech, ",")
	m.operator, m.reg = clean(r.Modem.GPP.Operator), clean(r.Modem.GPP.Reg)
	if v, err := strconv.Atoi(g.Signal.Value); err == nil {
		m.signal = v
	}
	return m, true
}

var (
	reDB     = regexp.MustCompile(`(?m)^\s*(RSRP|RSRQ|SNR):\s*'(-?[0-9.]+)`)
	reTAC    = regexp.MustCompile(`Tracking Area Code:\s*'([0-9]+)'`)
	reCI     = regexp.MustCompile(`Global Cell ID:\s*'([0-9]+)'`)
	reServ   = regexp.MustCompile(`Serving Cell ID:\s*'([0-9]+)'`)
	reEARFCN = regexp.MustCompile(`Absolute RF Channel Number:\s*'([0-9]+)'`)
	reTA     = regexp.MustCompile(`LTE Timing Advance:\s*'([0-9]+)'`)
	rePCI    = regexp.MustCompile(`Physical Cell ID:\s*'([0-9]+)'`)
)

func parseSignal(out string, m *modemState) {
	for _, x := range reDB.FindAllStringSubmatch(out, -1) {
		v, err := strconv.ParseFloat(x[2], 64)
		if err != nil {
			continue
		}
		switch x[1] {
		case "RSRP":
			if v > -140 && v < 0 {
				m.rsrp = v
			}
		case "RSRQ":
			m.rsrq = v
		case "SNR":
			m.snr = v
		}
	}
}

func parseCell(out string) lcdCellState {
	num := func(re *regexp.Regexp) int64 {
		if x := re.FindStringSubmatch(out); x != nil {
			if v, err := strconv.ParseInt(x[1], 10, 64); err == nil {
				return v
			}
		}
		return -1
	}
	s := lcdCellState{Serving: lteCell{TAC: num(reTAC), CI: num(reCI), PCI: num(reServ), EARFCN: int(num(reEARFCN)), TimingAdvanceU: int(num(reTA))}}
	s.Have = s.Serving.CI >= 0
	seen := map[string]bool{}
	for _, x := range rePCI.FindAllStringSubmatch(out, -1) {
		if x[1] != strconv.FormatInt(s.Serving.PCI, 10) {
			seen[x[1]] = true
		}
	}
	s.Neighbours = len(seen)
	return s
}

func modemLoop() {
	var lastMM time.Time
	for {
		watchMu.Lock()
		on, page := time.Since(watched) < 3*time.Second, watchPg
		watchMu.Unlock()
		if !on {
			time.Sleep(300 * time.Millisecond)
			continue
		}
		modemMu.Lock()
		m := modemCur
		modemMu.Unlock()
		if time.Since(lastMM) >= 10*time.Second {
			lastMM = time.Now()
			n, ok := parseMM(run(8*time.Second, "mmcli", "-m", "any", "-J"))
			if ok {
				n.rsrp, n.rsrq, n.snr, n.cell = m.rsrp, m.rsrq, m.snr, m.cell
			}
			m = n
		}
		if q, _ := filepath.Glob("/dev/wwan*qmi*"); m.present && len(q) > 0 {
			switch page {
			case lcdSignalPage:
				m.rsrp, m.rsrq, m.snr = math.NaN(), math.NaN(), math.NaN()
				parseSignal(run(6*time.Second, "qmicli", "-p", "-d", q[0], "--nas-get-signal-info"), &m)
			case lcdCellPage:
				m.cell = parseCell(run(6*time.Second, "qmicli", "-p", "-d", q[0], "--nas-get-cell-location-info"))
			}
		}
		modemMu.Lock()
		modemCur = m
		modemMu.Unlock()
		time.Sleep(2 * time.Second)
	}
}

// ---- system

// defaultRoute: the interface of the IPv4 default route with the lowest metric.
func defaultRoute(txt string) string {
	best, metric := "", math.MaxInt
	for _, l := range strings.Split(txt, "\n") {
		f := strings.Fields(l)
		if len(f) < 8 || f[1] != "00000000" || f[7] != "00000000" {
			continue
		}
		fl, _ := hex.DecodeString(fmt.Sprintf("%04s", f[3]))
		if len(fl) != 2 || fl[1]&1 == 0 { // RTF_UP
			continue
		}
		if m, err := strconv.Atoi(f[6]); err == nil && m < metric {
			best, metric = f[0], m
		}
	}
	return best
}

func ifaceIPv4(name string) string {
	ifc, err := net.InterfaceByName(name)
	if err != nil {
		return ""
	}
	addrs, _ := ifc.Addrs()
	for _, a := range addrs {
		if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil {
			return n.IP.String()
		}
	}
	return ""
}

func maxThermalC() float64 {
	m := 0.0
	zs, _ := filepath.Glob("/sys/class/thermal/thermal_zone*/temp")
	for _, z := range zs {
		if v, err := strconv.ParseFloat(readTrim(z), 64); err == nil && v/1000 > m && v < 150000 {
			m = v / 1000
		}
	}
	return m
}

func battery() (pct int, charging, usb bool) {
	pct = -1
	ds, _ := filepath.Glob("/sys/class/power_supply/*")
	for _, d := range ds {
		if readTrim(d+"/type") == "Battery" {
			if v, err := strconv.Atoi(readTrim(d + "/capacity")); err == nil && v >= 0 && v <= 100 {
				pct = v
			}
			charging = readTrim(d+"/status") == "Charging"
		} else if readTrim(d+"/online") == "1" {
			usb = true
		}
	}
	return
}

var (
	rateIf     string
	rateRX     uint64
	rateTX     uint64
	rateAt     time.Time
	cpuBusy    uint64
	cpuTotal   uint64
	wifiAt     time.Time
	wifiMod    time.Time // modification time of /etc/config/wireless at the last read
	wifiKey    string
	wifiSt     lcdWifiState
	clientsAt  time.Time
	clientsNum = -1
)

func rates(ifc string) (down, up float64) {
	rd := func(k string) uint64 {
		v, _ := strconv.ParseUint(readTrim("/sys/class/net/"+ifc+"/statistics/"+k), 10, 64)
		return v
	}
	rx, tx, now := rd("rx_bytes"), rd("tx_bytes"), time.Now()
	if dt := now.Sub(rateAt).Seconds(); ifc == rateIf && dt > 0 && rx >= rateRX && tx >= rateTX {
		down, up = float64(rx-rateRX)/dt, float64(tx-rateTX)/dt
	}
	rateIf, rateRX, rateTX, rateAt = ifc, rx, tx, now
	return
}

func cpuPct() float64 {
	l, _, _ := strings.Cut(readTrim("/proc/stat"), "\n")
	f := strings.Fields(l)
	if len(f) < 6 {
		return 0
	}
	var total, idle uint64
	for i, x := range f[1:] {
		v, _ := strconv.ParseUint(x, 10, 64)
		if i < 8 {
			total += v
		}
		if i == 3 || i == 4 {
			idle += v
		}
	}
	busy := total - idle
	p := 0.0
	if cpuTotal > 0 && total > cpuTotal && busy >= cpuBusy {
		p = 100 * float64(busy-cpuBusy) / float64(total-cpuTotal)
	}
	cpuBusy, cpuTotal = busy, total
	return p
}

func memInfo() (used, total uint64) {
	var avail uint64
	sc := bufio.NewScanner(bytes.NewReader([]byte(readTrim("/proc/meminfo"))))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) < 2 {
			continue
		}
		v, _ := strconv.ParseUint(f[1], 10, 64)
		switch f[0] {
		case "MemTotal:":
			total = v << 10
		case "MemAvailable:":
			avail = v << 10
		}
	}
	return total - min(avail, total), total
}

// parseWireless picks the first enabled AP from `uci show wireless`.
func parseWireless(out string) (ssid, key, enc string, hidden bool) {
	type sec map[string]string
	secs, order := map[string]sec{}, []string{}
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(l, "=")
		p := strings.SplitN(k, ".", 3)
		if !ok || len(p) < 2 {
			continue
		}
		if secs[p[1]] == nil {
			secs[p[1]] = sec{}
			order = append(order, p[1])
		}
		v = strings.TrimSuffix(strings.TrimPrefix(v, "'"), "'")
		v = strings.ReplaceAll(v, `'\''`, `'`)
		if len(p) == 3 {
			secs[p[1]][p[2]] = v
		} else {
			secs[p[1]]["."] = v
		}
	}
	for _, n := range order {
		s := secs[n]
		if s["."] != "wifi-iface" || s["mode"] != "ap" || s["disabled"] == "1" || s["ssid"] == "" {
			continue
		}
		if d := secs[s["device"]]; d != nil && d["disabled"] == "1" {
			continue
		}
		return s["ssid"], s["key"], s["encryption"], s["hidden"] == "1"
	}
	return
}

func wifiQR() lcdWifiState {
	// the Wi-Fi settings change once in a blue moon: read them again only when the file is newer
	if st, err := os.Stat("/etc/config/wireless"); err == nil && st.ModTime().Equal(wifiMod) && !wifiAt.IsZero() {
		return wifiSt
	} else if err == nil {
		wifiMod = st.ModTime()
	}
	wifiAt = time.Now()
	ssid, key, enc, hidden := parseWireless(run(3*time.Second, "uci", "-q", "show", "wireless"))
	if ssid == "" {
		wifiKey, wifiSt = "", lcdWifiState{}
		return wifiSt
	}
	if enc == "none" || enc == "owe" {
		enc, key = "", ""
	}
	if t := wifiQRText(ssid, key, enc, hidden); t != wifiKey {
		wifiKey, wifiSt = t, lcdWifiState{SSID: ssid, Code: wifiQRCode(t)}
	}
	return wifiSt
}

func wifiClients() int {
	if time.Since(clientsAt) < 30*time.Second {
		return clientsNum
	}
	clientsAt, clientsNum = time.Now(), 0
	ifc := ""
	for _, l := range strings.Split(run(3*time.Second, "iw", "dev"), "\n") {
		f := strings.Fields(l)
		if len(f) == 2 && f[0] == "Interface" {
			ifc = f[1]
		}
		if len(f) == 2 && f[0] == "type" && f[1] == "AP" && ifc != "" {
			clientsNum += strings.Count(run(3*time.Second, "iw", "dev", ifc, "station", "dump"), "Station ")
		}
	}
	return clientsNum
}

func collect(page int) lcdData {
	watchMu.Lock()
	watched, watchPg = time.Now(), page
	watchMu.Unlock()
	modemMu.Lock()
	m := modemCur
	modemMu.Unlock()
	d := lcdData{VoLTE: readVoLTE() && !offLTE(m.tech), IMS: imsState(), Present: m.present, Operator: m.operator, Tech: m.tech, State: m.state, Registration: m.reg, Signal: m.signal,
		RSRP: m.rsrp, RSRQ: m.rsrq, SNR: m.snr, Cell: m.cell, Clients: -1, Now: time.Now()}
	d.Cell.Tech = d.Tech
	d.Uplink = defaultRoute(readTrim("/proc/net/route"))
	if d.Uplink != "" {
		d.DownBps, d.UpBps = rates(d.Uplink)
		d.WANIP = ifaceIPv4(d.Uplink)
	}
	d.LANIP = ifaceIPv4("br-lan")
	d.BattPct, d.Charging, d.OnUSB = battery()
	d.TempC = maxThermalC()
	d.CPUPct = cpuPct()
	d.MemUsed, d.MemTotal = memInfo()
	var st syscall.Statfs_t
	if syscall.Statfs("/overlay", &st) == nil || syscall.Statfs("/", &st) == nil {
		d.DiskTotal = st.Blocks * uint64(st.Bsize)
		d.DiskUsed = d.DiskTotal - st.Bavail*uint64(st.Bsize)
	}
	khz := func(f string) int {
		v, _ := strconv.Atoi(readTrim("/sys/devices/system/cpu/cpu0/cpufreq/" + f))
		return v / 1000
	}
	d.CPUMHz, d.CPUMaxMHz = khz("scaling_cur_freq"), khz("scaling_max_freq")
	switch page {
	case 2:
		d.Clients = wifiClients()
	case 4:
		d.Wifi = wifiQR()
	case lcdAQIPage:
		d.AQI = airQuality()
	case lcdGPSPage:
		d.GPS = gpsState()
	case lcdPhonePage:
		if msgs := readSMS(smsKeep); len(msgs) > 0 {
			d.SMSTotal, d.SMSLast = len(msgs), msgs[0]
		}
	}
	return d
}

// ---- air quality: Open-Meteo, only while its page is showing, at most every 30 minutes

var (
	aqiMu                sync.Mutex
	aqiCur               lcdAQIState
	aqiFetched, aqiTried time.Time
	aqiBusy              bool
)

func fitCity(c string) string {
	if c == "" {
		return "AQI"
	}
	if fontSmall.width(c+" AQI") <= 66 {
		return c + " AQI"
	}
	return c
}

func parseAQI(b []byte) (lcdAQIState, error) {
	var r struct {
		Offset  int `json:"utc_offset_seconds"`
		Current struct {
			Time  string   `json:"time"`
			AQI   *float64 `json:"us_aqi"`
			Sub25 float64  `json:"us_aqi_pm2_5"`
			Sub10 float64  `json:"us_aqi_pm10"`
			PM25  float64  `json:"pm2_5"`
			PM10  float64  `json:"pm10"`
		} `json:"current"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return lcdAQIState{}, err
	}
	at, err := time.ParseInLocation("2006-01-02T15:04", r.Current.Time, time.FixedZone("", r.Offset))
	if err != nil || r.Current.AQI == nil {
		return lcdAQIState{}, fmt.Errorf("no air quality in the answer")
	}
	return lcdAQIState{AQI: int(*r.Current.AQI + 0.5), PM25: r.Current.PM25, PM10: r.Current.PM10,
		SubPM25: int(r.Current.Sub25), SubPM10: int(r.Current.Sub10), At: at}, nil
}

// aqiNoLocation is the error of the air page while latitude and longitude are not set.
const aqiNoLocation = "no location set"

func airQuality() lcdAQIState {
	if math.IsNaN(cfg.lat) || math.IsNaN(cfg.lon) {
		return lcdAQIState{City: cfg.city, Err: aqiNoLocation}
	}
	aqiMu.Lock()
	defer aqiMu.Unlock()
	if !aqiBusy && time.Since(aqiFetched) >= 30*time.Minute && time.Since(aqiTried) >= 2*time.Minute {
		aqiBusy, aqiTried = true, time.Now()
		go func() {
			u := fmt.Sprintf("https://air-quality-api.open-meteo.com/v1/air-quality?latitude=%.3f&longitude=%.3f&current=us_aqi,us_aqi_pm2_5,us_aqi_pm10,pm2_5,pm10&timezone=auto", cfg.lat, cfg.lon)
			s, err := parseAQI([]byte(run(25*time.Second, "uclient-fetch", "-q", "-T", "20", "-O", "-", u)))
			aqiMu.Lock()
			defer aqiMu.Unlock()
			aqiBusy = false
			if err != nil {
				log.Printf("air quality: %v", err)
				aqiCur.Err = err.Error()
				return
			}
			aqiCur, aqiFetched = s, time.Now()
		}()
	}
	s := aqiCur
	s.City = cfg.city
	return s
}

// aqiCategory: US EPA categories, colours dark enough for white text.
func aqiCategory(aqi int) (string, color.RGBA) {
	switch {
	case aqi <= 50:
		return "Good", colGreen
	case aqi <= 100:
		return "Moderate", colWarn
	case aqi <= 150:
		return "Sensitive groups", colOrange
	case aqi <= 200:
		return "Unhealthy", colBad
	case aqi <= 300:
		return "Very unhealthy", colPurple
	}
	return "Hazardous", color.RGBA{120, 20, 45, 255}
}
