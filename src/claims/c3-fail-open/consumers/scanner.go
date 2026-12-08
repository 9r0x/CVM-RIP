package main

import (
	"bufio"
	"fmt"
	"os"
	"strings"
)

func main() {
	f, err := os.Open(os.Args[1])
	if err != nil {
		panic(err)
	}
	s := bufio.NewScanner(f)
	n := 0
	for s.Scan() {
		if !strings.HasPrefix(s.Text(), "#") {
			n++
		}
	}
	fmt.Printf("Scan: %d lines then false; Err: %v\n", n, s.Err())
}
