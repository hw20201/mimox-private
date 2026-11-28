// Package procmatch holds the program-name wildcard shared by the process
// proxy (core/proxifier) and the child-process tracking (core/svc), so a
// rule means the same in both (review 0.7.5 #12).
package procmatch

// Wildcard matches s against pat: '*' any run (also across '\'), '?' one
// character — a character, not a byte, so Chinese file names match as
// written. Callers lower-case both sides for a case-insensitive match.
func Wildcard(pat, s string) bool {
	pr, sr := []rune(pat), []rune(s)
	pi, si, star, mark := 0, 0, -1, 0
	for si < len(sr) {
		switch {
		case pi < len(pr) && (pr[pi] == '?' || pr[pi] == sr[si]):
			pi++
			si++
		case pi < len(pr) && pr[pi] == '*':
			star, mark = pi, si
			pi++
		case star >= 0:
			pi = star + 1
			mark++
			si = mark
		default:
			return false
		}
	}
	for pi < len(pr) && pr[pi] == '*' {
		pi++
	}
	return pi == len(pr)
}
