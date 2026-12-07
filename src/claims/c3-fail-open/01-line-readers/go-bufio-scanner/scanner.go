package main

import (
	"bufio"
	"fmt"
	"syscall"
)

type eioReader struct{ served bool }

func (r *eioReader) Read(p []byte) (int, error) {
	if r.served {
		return 0, syscall.EIO
	}
	r.served = true
	return copy(p, []byte("alice\nbob\n")), nil
}

func main() {
	s := bufio.NewScanner(&eioReader{})
	n := 0
	for s.Scan() {
		n++
	}
	fmt.Printf("bare idiom  : read %d lines then Scan() returned false (looks like EOF)\n", n)
	fmt.Printf("s.Err()     : %v  <-- the EIO, discarded by the idiom above\n", s.Err())
	fmt.Println("\n=> a guest allowlist scanned this way silently loses every line after")
	fmt.Println("   the tampered sector, with no error observed unless Err() is checked.")
}
