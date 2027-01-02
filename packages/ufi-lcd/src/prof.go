package main

import (
	"log"
	"os"
	"runtime/pprof"
	"time"
)

// UFI_LCD_PROF=/tmp/lcd.prof ufi-lcd records 30 s of CPU profile and goes on: where the time goes on the real
// hardware (read it with: go tool pprof ufi-lcd /tmp/lcd.prof; build without -s -w to get names).
func startProfile() {
	path := os.Getenv("UFI_LCD_PROF")
	if path == "" {
		return
	}
	f, err := os.Create(path)
	if err != nil {
		log.Printf("profile: %v", err)
		return
	}
	pprof.StartCPUProfile(f)
	go func() {
		time.Sleep(30 * time.Second)
		pprof.StopCPUProfile()
		f.Close()
		log.Printf("profile written to %s", path)
	}()
}
