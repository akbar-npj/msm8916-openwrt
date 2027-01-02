package main

// VoLTE registration for the display: imsd (the AP-side IMS stack) rewrites a small JSON file on every change of its
// registration. The file alone can be stale (imsd killed, router crash), so it only counts while the process exists.

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var imsStatusFile = "/var/run/imsd/status.json"

type imsStatus struct {
	Registered bool  `json:"registered"`
	Since      int64 `json:"since"`
	Updated    int64 `json:"updated"`
}

var (
	imsdPid  string    // /proc entry that was imsd last time: one read instead of a walk over every process
	imsdScan time.Time // when the whole of /proc was last walked
)

func imsdRunning() bool {
	if imsdPid != "" && strings.TrimSpace(readTrim("/proc/"+imsdPid+"/comm")) == "imsd" {
		return true
	}
	imsdPid = ""
	if time.Since(imsdScan) < 10*time.Second { // not there: look again only now and then
		return false
	}
	imsdScan = time.Now()
	comms, _ := filepath.Glob("/proc/[0-9]*/comm")
	for _, p := range comms {
		if strings.TrimSpace(readTrim(p)) == "imsd" {
			imsdPid = strings.Split(p, "/")[2]
			return true
		}
	}
	return false
}

// The modem's own IMS stack (imsdcm and the modem's firmware) does not write a file; ask the modem. One query is a
// process, so the answer is kept for a while.
var (
	modemIMSAt time.Time
	modemIMSOk bool
)

func modemIMSRegistered() bool {
	if time.Since(modemIMSAt) < 15*time.Second {
		return modemIMSOk
	}
	modemIMSAt = time.Now()
	modemIMSOk = false
	dev, _ := filepath.Glob("/dev/wwan*qmi*")
	if len(dev) == 0 {
		return false
	}
	out := run(4*time.Second, "qmicli", "-p", "-d", dev[0], "--imsa-get-ims-registration-status")
	modemIMSOk = strings.Contains(out, "Status: 'registered'")
	return modemIMSOk
}

// readVoLTE reports whether the line is registered on IMS right now, through imsd or through the modem's own stack.
func readVoLTE() bool {
	if imsdRunning() {
		b, err := os.ReadFile(imsStatusFile)
		if err != nil {
			return false
		}
		var s imsStatus
		return json.Unmarshal(b, &s) == nil && s.Registered
	}
	return modemIMSRegistered()
}
