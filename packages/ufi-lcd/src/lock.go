package main

import (
	"fmt"
	"os"
	"syscall"
)

var lockFile = "/var/run/ufi-lcd.lock"

// dashLock keeps the lock file open for the life of the process: the flock goes away with the descriptor.
var dashLock *os.File

// lockDashboards takes an exclusive, non-blocking lock. It fails when another dashboards process already holds it.
func lockDashboards() error {
	f, err := os.OpenFile(lockFile, os.O_CREATE|os.O_RDWR, 0o644)
	if err != nil {
		return nil // no /var/run (tests, odd systems): do not refuse to run
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		f.Close()
		return fmt.Errorf("another ufi-lcd is already drawing the dashboards (%s is locked)", lockFile)
	}
	dashLock = f
	return nil
}
