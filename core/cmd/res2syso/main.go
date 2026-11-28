// res2syso turns a compiled Windows resource file (.res, from rc.exe) into a
// COFF object with a .rsrc section that Go's linker picks up (.syso): the
// icon, manifest and version info of mimox-setup.exe. (cvtres.exe output is
// refused by Go's linker.)
//
//	res2syso -in setup.res -out rsrc_windows_amd64.syso
package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"flag"
	"fmt"
	"os"
	"sort"
)

func main() {
	in := flag.String("in", "", ".res file")
	out := flag.String("out", "", ".syso file")
	flag.Parse()
	b, err := os.ReadFile(*in)
	if err == nil {
		var res []resource
		if res, err = parseRes(b); err == nil {
			err = os.WriteFile(*out, buildCOFF(res), 0o644)
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "res2syso:", err)
		os.Exit(1)
	}
}

type resource struct {
	typ, name uint16
	lang      uint16
	data      []byte
}

// parseRes reads the RESOURCEHEADER entries of a .res file. Only numeric
// types and names (what setup.rc uses).
func parseRes(b []byte) ([]resource, error) {
	var out []resource
	le := binary.LittleEndian
	p := 0
	for p+8 <= len(b) {
		dataSize := int(le.Uint32(b[p:]))
		headerSize := int(le.Uint32(b[p+4:]))
		if headerSize < 16 || p+headerSize+dataSize > len(b) {
			return nil, errors.New("bad .res header")
		}
		h := b[p : p+headerSize]
		q := 8
		id := func() (uint16, error) {
			if le.Uint16(h[q:]) != 0xFFFF {
				return 0, errors.New("named resources are not supported")
			}
			v := le.Uint16(h[q+2:])
			q += 4
			return v, nil
		}
		typ, err := id()
		if err != nil {
			return nil, err
		}
		name, err := id()
		if err != nil {
			return nil, err
		}
		q = (q + 3) &^ 3
		lang := le.Uint16(h[q+6:]) // DataVersion(4) MemoryFlags(2) LanguageId(2)
		data := b[p+headerSize : p+headerSize+dataSize]
		if !(typ == 0 && dataSize == 0) {
			out = append(out, resource{typ, name, lang, data})
		}
		p += headerSize + dataSize
		p = (p + 3) &^ 3
	}
	return out, nil
}

// buildCOFF lays out the resource directory (type → name → language), the
// data entries (their data RVAs relocated, IMAGE_REL_AMD64_ADDR32NB) and the
// data, as one .rsrc section.
func buildCOFF(res []resource) []byte {
	sort.Slice(res, func(i, j int) bool {
		a, b := res[i], res[j]
		if a.typ != b.typ {
			return a.typ < b.typ
		}
		if a.name != b.name {
			return a.name < b.name
		}
		return a.lang < b.lang
	})
	type nameGroup struct {
		name  uint16
		items []int
	}
	type typeGroup struct {
		typ   uint16
		names []*nameGroup
	}
	var types []*typeGroup
	for i, r := range res {
		if len(types) == 0 || types[len(types)-1].typ != r.typ {
			types = append(types, &typeGroup{typ: r.typ})
		}
		t := types[len(types)-1]
		if len(t.names) == 0 || t.names[len(t.names)-1].name != r.name {
			t.names = append(t.names, &nameGroup{name: r.name})
		}
		n := t.names[len(t.names)-1]
		n.items = append(n.items, i)
	}

	// Sizes: every directory is 16 bytes + 8 per entry.
	dir := func(n int) int { return 16 + 8*n }
	off := dir(len(types))
	typeOff := make([]int, len(types))
	for i, t := range types {
		typeOff[i] = off
		off += dir(len(t.names))
	}
	nameOff := map[*nameGroup]int{}
	for _, t := range types {
		for _, n := range t.names {
			nameOff[n] = off
			off += dir(len(n.items))
		}
	}
	entryOff := make([]int, len(res))
	for i := range res {
		entryOff[i] = off
		off += 16
	}
	dataOff := make([]int, len(res))
	for i, r := range res {
		off = (off + 7) &^ 7
		dataOff[i] = off
		off += len(r.data)
	}
	sec := make([]byte, (off+7)&^7)
	le := binary.LittleEndian
	writeDir := func(at, count int) {
		le.PutUint16(sec[at+14:], uint16(count)) // NumberOfIdEntries
	}
	entry := func(at, i int, id uint16, target int, sub bool) {
		e := at + 16 + 8*i
		le.PutUint32(sec[e:], uint32(id))
		v := uint32(target)
		if sub {
			v |= 0x80000000
		}
		le.PutUint32(sec[e+4:], v)
	}
	writeDir(0, len(types))
	var relocs []uint32
	for ti, t := range types {
		entry(0, ti, t.typ, typeOff[ti], true)
		writeDir(typeOff[ti], len(t.names))
		for ni, n := range t.names {
			entry(typeOff[ti], ni, n.name, nameOff[n], true)
			writeDir(nameOff[n], len(n.items))
			for li, ri := range n.items {
				entry(nameOff[n], li, res[ri].lang, entryOff[ri], false)
				e := entryOff[ri]
				le.PutUint32(sec[e:], uint32(dataOff[ri])) // RVA after relocation
				le.PutUint32(sec[e+4:], uint32(len(res[ri].data)))
				relocs = append(relocs, uint32(e))
				copy(sec[dataOff[ri]:], res[ri].data)
			}
		}
	}

	const fileHdr, secHdr = 20, 40
	rawPtr := fileHdr + secHdr
	relocPtr := rawPtr + len(sec)
	symPtr := relocPtr + 10*len(relocs)
	var w bytes.Buffer
	put := func(v any) { binary.Write(&w, le, v) }
	put(uint16(0x8664)) // AMD64
	put(uint16(1))      // sections
	put(uint32(0))      // timestamp
	put(uint32(symPtr))
	put(uint32(1)) // symbols
	put(uint16(0)) // optional header
	put(uint16(0)) // characteristics
	w.WriteString(".rsrc\x00\x00\x00")
	put(uint32(0)) // VirtualSize
	put(uint32(0)) // VirtualAddress
	put(uint32(len(sec)))
	put(uint32(rawPtr))
	put(uint32(relocPtr))
	put(uint32(0)) // line numbers
	put(uint16(len(relocs)))
	put(uint16(0))
	put(uint32(0x40000040)) // INITIALIZED_DATA | MEM_READ
	w.Write(sec)
	for _, r := range relocs {
		put(r)         // VirtualAddress (offset in the section)
		put(uint32(0)) // symbol 0: .rsrc
		put(uint16(3)) // IMAGE_REL_AMD64_ADDR32NB
	}
	w.WriteString(".rsrc\x00\x00\x00")
	put(uint32(0)) // value
	put(int16(1))  // section 1
	put(uint16(0)) // type
	put(uint8(3))  // IMAGE_SYM_CLASS_STATIC
	put(uint8(0))  // aux symbols
	put(uint32(4)) // empty string table
	return w.Bytes()
}
