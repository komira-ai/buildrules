package main

import "C"

import "example.com/greet"

//export Hello
func Hello() { println(greet.Greet("c")) }

func main() {}
