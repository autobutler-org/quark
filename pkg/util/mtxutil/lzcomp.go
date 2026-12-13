package mtxutil

// cspell:ignore ahuff LZCOMP mtxutil

// LZCOMP is MTX's entropy stage: an LZ77 variant whose literals, copy lengths
// and copy distances are each coded with an adaptive Huffman tree, optionally
// over a run-length coded stream. This is a decoder for the format the W3C
// submission's Appendix C sample code writes.

// lzPreload is the constant data both sides put in front of the history, so
// that the first bytes of a block can already be copies.
const lzPreload = 2*32*96 + 4*256

// lzMax2ByteDist is the distance from which a copy is at least three bytes
// long rather than two.
const lzMax2ByteDist = 512

// bitReader reads a block's bits, most significant first. Past the end it
// reads zeros and records that it ran out, which the decoder checks before
// every symbol so a truncated block cannot loop.
type bitReader struct {
	buf []byte
	pos int
	bit uint
	eof bool
}

func (b *bitReader) readBit() int {
	if b.pos >= len(b.buf) {
		b.eof = true
		return 0
	}
	v := int(b.buf[b.pos]>>(7-b.bit)) & 1
	if b.bit++; b.bit == 8 {
		b.bit = 0
		b.pos++
	}
	return v
}

func (b *bitReader) readValue(bits int) int {
	v := 0
	for range bits {
		v = v<<1 | b.readBit()
	}
	return v
}

// ahuffNode is one node of an adaptive Huffman tree. code is the symbol of a
// leaf and -1 for an internal node.
type ahuffNode struct {
	up, left, right, code int
	weight                int64
}

// ahuff is an adaptive Huffman tree over the symbols [0, rng), in the
// sibling-property layout of the sample code: node 1 is the root, and the
// weights never increase with the index.
type ahuff struct {
	tree        []ahuffNode
	symbolIndex []int
	r           *bitReader
}

const ahuffRoot = 1

func newAhuff(r *bitReader, rng int) *ahuff {
	t := &ahuff{tree: make([]ahuffNode, 2*rng), symbolIndex: make([]int, rng), r: r}
	for i := 2; i < 2*rng; i++ {
		t.tree[i].up = i / 2
		t.tree[i].weight = 1
	}
	for i := 1; i < rng; i++ {
		t.tree[i].left = 2 * i
		t.tree[i].right = 2*i + 1
	}
	for i := range rng {
		t.tree[i].code = -1
		t.tree[rng+i] = ahuffNode{up: (rng + i) / 2, left: -1, right: -1, code: i, weight: 1}
		t.symbolIndex[i] = rng + i
	}
	t.initWeight(ahuffRoot)
	if rng > 256 && rng < 512 {
		// The symbol tree starts out favoring the shortest copies and the
		// one-byte copies.
		t.updateWeight(t.symbolIndex[256])
		t.updateWeight(t.symbolIndex[257])
		for range 12 {
			t.updateWeight(t.symbolIndex[rng-3]) // DUP2
		}
		for range 6 {
			t.updateWeight(t.symbolIndex[rng-2]) // DUP4
		}
	} else {
		for range 2 {
			for i := range rng {
				t.updateWeight(t.symbolIndex[i])
			}
		}
	}
	return t
}

func (t *ahuff) initWeight(a int) int64 {
	if t.tree[a].code < 0 {
		t.tree[a].weight = t.initWeight(t.tree[a].left) + t.initWeight(t.tree[a].right)
	}
	return t.tree[a].weight
}

// swapNodes exchanges the subtrees at a and b, which have the same weight,
// leaving each position's parent link in place.
func (t *ahuff) swapNodes(a, b int) {
	tree := t.tree
	upa, upb := tree[a].up, tree[b].up
	tree[a], tree[b] = tree[b], tree[a]
	tree[a].up, tree[b].up = upa, upb
	for _, n := range [2]int{a, b} {
		if code := tree[n].code; code < 0 {
			tree[tree[n].left].up = n
			tree[tree[n].right].up = n
		} else {
			t.symbolIndex[code] = n
		}
	}
}

// updateWeight adds one to the weight of the node at a and each of its
// ancestors, swapping nodes first so the weights stay ordered.
func (t *ahuff) updateWeight(a int) {
	tree := t.tree
	for a != ahuffRoot {
		w := tree[a].weight
		if b := a - 1; tree[b].weight == w {
			for tree[b].weight == w {
				b--
			}
			if b++; b > ahuffRoot {
				t.swapNodes(a, b)
				a = b
			}
		}
		tree[a].weight = w + 1
		a = tree[a].up
	}
	tree[ahuffRoot].weight++
}

func (t *ahuff) readSymbol() int {
	a := ahuffRoot
	for t.tree[a].code < 0 {
		if t.r.readBit() != 0 {
			a = t.tree[a].right
		} else {
			a = t.tree[a].left
		}
	}
	symbol := t.tree[a].code
	t.updateWeight(a)
	return symbol
}

// lzDecode decompresses one LZCOMP block. It refuses a block that declares,
// or expands to, more than limit bytes, and any block that is truncated or
// refers back before the start of its history.
func lzDecode(in []byte, limit int) ([]byte, error) {
	r := &bitReader{buf: in}
	runLength := r.readBit() == 1
	distTree := newAhuff(r, 8)
	lenTree := newAhuff(r, 8)
	outLen := r.readValue(24)
	if r.eof {
		return nil, malformed("truncated block")
	}
	if outLen > limit {
		return nil, ErrTooLarge
	}
	distRanges := 1
	for 1<<(3*distRanges) < outLen {
		distRanges++
	}
	dup2 := 256 + 8*distRanges
	dup4, dup6 := dup2+1, dup2+2
	symTree := newAhuff(r, dup2+3)

	// The history grows as the block decodes rather than to the length it
	// claims, so a short block claiming a long output costs little.
	hist := make([]byte, lzPreload, lzPreload+min(outLen, 4*len(in)))
	i := 0
	for k := range 32 {
		for j := range 96 {
			hist[i], hist[i+1] = byte(k), byte(j)
			i += 2
		}
	}
	for j := 0; i < lzPreload; j++ {
		hist[i], hist[i+1], hist[i+2], hist[i+3] = byte(j), byte(j), byte(j), byte(j)
		i += 4
	}

	end := lzPreload + outLen
	for len(hist) < end {
		if r.eof {
			return nil, malformed("truncated block")
		}
		symbol := symTree.readSymbol()
		switch {
		case symbol < 256:
			hist = append(hist, byte(symbol))
		case symbol == dup2:
			hist = append(hist, hist[len(hist)-2])
		case symbol == dup4:
			hist = append(hist, hist[len(hist)-4])
		case symbol == dup6:
			hist = append(hist, hist[len(hist)-6])
		default:
			bits := symbol - 256
			ranges := bits/8 + 1
			length := 0
			for {
				length = length<<2 | bits&3
				if bits&4 == 0 {
					break
				}
				if r.eof || length > outLen {
					return nil, malformed("copy too long")
				}
				bits = lenTree.readSymbol()
			}
			length += 2
			distance := 0
			for range ranges {
				distance = distance<<3 | distTree.readSymbol()
			}
			distance++
			if distance >= lzMax2ByteDist {
				length++
			}
			start := len(hist) - distance - length + 1
			if start < 0 || length > end-len(hist) {
				return nil, malformed("copy out of range")
			}
			for j := range length {
				hist = append(hist, hist[start+j])
			}
		}
	}
	if r.eof {
		return nil, malformed("truncated block")
	}
	if !runLength {
		return hist[lzPreload:], nil
	}
	return unRunLength(hist[lzPreload:], limit)
}

// unRunLength expands the run-length stage: the first byte is the escape;
// escape, 0 is the escape byte itself, and escape, n, b is n copies of b.
func unRunLength(in []byte, limit int) ([]byte, error) {
	if len(in) == 0 {
		return nil, nil
	}
	escape := in[0]
	out := make([]byte, 0, min(len(in), limit))
	for i := 1; i < len(in); i++ {
		b := in[i]
		if b != escape {
			out = append(out, b)
			continue
		}
		if i+1 >= len(in) {
			return nil, malformed("truncated run")
		}
		n := int(in[i+1])
		if n == 0 {
			out = append(out, escape)
			i++
			continue
		}
		if i+2 >= len(in) {
			return nil, malformed("truncated run")
		}
		if len(out)+n > limit {
			return nil, ErrTooLarge
		}
		for range n {
			out = append(out, in[i+2])
		}
		i += 2
	}
	if len(out) > limit {
		return nil, ErrTooLarge
	}
	return out, nil
}
