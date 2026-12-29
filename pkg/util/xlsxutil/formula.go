package xlsxutil

// cspell:ignore xlfn

import (
	"errors"
	"math"
	"regexp"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	// maxFormulaText is the longest formula Excel accepts, in characters.
	maxFormulaText = 8192
	// maxFormulaString is the longest piece of quoted text inside one.
	maxFormulaString = 255
	// maxFormulaDepth is how deep a formula may nest. Excel allows 64 levels.
	maxFormulaDepth = 60
	// maxFormulaArgs is how many arguments one call may have.
	maxFormulaArgs = 255
	// maxExcelColumn and maxExcelRow are the last cell of an Excel sheet,
	// XFD1048576.
	maxExcelColumn = 16384
	maxExcelRow    = 1048576
)

// errFormula says a formula has no Excel counterpart. The caller falls back to
// the formula's result or its text, so nothing tells one reason from another.
var errFormula = errors.New("xlsxutil: no Excel counterpart")

var (
	excelRef  = regexp.MustCompile(`^\$?([A-Z]{1,3})\$?([1-9][0-9]{0,6})$`)
	editorRef = regexp.MustCompile(`^[A-Z]+[1-9][0-9]*$`)
)

// How tightly a translated piece holds together, loosest first. A piece is
// put in parentheses where a tighter one is needed.
const (
	bindSign = iota
	bindCompare
	bindAdd
	bindMultiply
	bindPower
	bindWhole
)

// piece is part of a formula, already in Excel's dialect.
type piece struct {
	text string
	bind int
	// quoted is set on a piece of quoted text, ref on a single cell and
	// cells on a range.
	quoted, ref, cells bool
}

// formulaFunction is how one of the editor's functions is written in Excel.
// The editor's functions are packages/quark_formula's builtins.
type formulaFunction struct {
	least, most int
	// ranges says the function takes ranges, not only single values.
	ranges bool
	// write builds the call when it is not simply the same one.
	write func(args []piece) (piece, error)
}

var formulaFunctions = map[string]formulaFunction{
	"SUM":        {least: 1, most: maxFormulaArgs, ranges: true},
	"AVERAGE":    {least: 1, most: maxFormulaArgs, ranges: true},
	"MIN":        {least: 1, most: maxFormulaArgs, ranges: true},
	"MAX":        {least: 1, most: maxFormulaArgs, ranges: true},
	"COUNT":      {least: 1, most: maxFormulaArgs, ranges: true},
	"COUNTA":     {least: 1, most: maxFormulaArgs, ranges: true},
	"AND":        {least: 1, most: maxFormulaArgs, ranges: true},
	"OR":         {least: 1, most: maxFormulaArgs, ranges: true},
	"ABS":        {least: 1, most: 1},
	"POWER":      {least: 2, most: 2},
	"SQRT":       {least: 1, most: 1},
	"LEN":        {least: 1, most: 1},
	"UPPER":      {least: 1, most: 1},
	"LOWER":      {least: 1, most: 1},
	"TRIM":       {least: 1, most: 1},
	"LEFT":       {least: 1, most: 2},
	"RIGHT":      {least: 1, most: 2},
	"MID":        {least: 3, most: 3},
	"FIND":       {least: 2, most: 3},
	"SUBSTITUTE": {least: 3, most: 4},
	"IF":         {least: 3, most: 3},
	"NOT":        {least: 1, most: 1},
	"IFERROR":    {least: 2, most: 2},
	"ISBLANK":    {least: 1, most: 1},
	"ISNUMBER":   {least: 1, most: 1},
	"ISTEXT":     {least: 1, most: 1},
	// Excel wants the number of places, which the editor lets one leave out.
	"ROUND": {least: 1, most: 2, write: func(args []piece) (piece, error) {
		if len(args) == 1 {
			args = append(args, piece{text: "0", bind: bindWhole})
		}
		return call("ROUND", args), nil
	}},
	// The editor's FLOOR and CEILING round to whole numbers. Excel's want a
	// multiple to round to, and refuse some negative numbers.
	"FLOOR": {least: 1, most: 1, write: func(args []piece) (piece, error) {
		return call("INT", args), nil
	}},
	"CEILING": {least: 1, most: 1, write: func(args []piece) (piece, error) {
		return piece{text: "-INT(-" + args[0].within(bindWhole) + ")", bind: bindSign}, nil
	}},
	"MOD": {least: 2, most: 2, write: func(args []piece) (piece, error) {
		return remainder(args[0], args[1]), nil
	}},
	// CONCAT is newer than Excel 2016, and only it takes ranges.
	"CONCAT": {least: 1, most: maxFormulaArgs, ranges: true, write: func(args []piece) (piece, error) {
		for _, arg := range args {
			if arg.cells {
				return call("_xlfn.CONCAT", args), nil
			}
		}
		return call("CONCATENATE", args), nil
	}},
	"COUNTIF": {least: 2, most: 2, ranges: true, write: func(args []piece) (piece, error) {
		if !args[0].cells && !args[0].ref || args[1].cells {
			return piece{}, errFormula
		}
		// The condition is text, with comparisons of its own to translate. For
		// "not equal", Excel also counts the cells of another kind, such as the
		// numbers beside some text, and would come to a different count.
		if args[1].quoted {
			switch rest := args[1].text[1:]; {
			case strings.HasPrefix(rest, "!="), strings.HasPrefix(rest, "<>"):
				return piece{}, errFormula
			case strings.HasPrefix(rest, "=="):
				args[1].text = `"=` + rest[2:]
			}
		}
		return call("COUNTIF", args), nil
	}},
}

// excelFormula translates a cell's formula, with its leading "=", into the
// one Excel stores, without it. False means Excel has no counterpart: the
// formula is broken, calls something the editor does not have either, or is
// past one of Excel's limits. Excel refuses to open a workbook holding a
// formula it cannot read, so anything doubtful is refused here.
//
// The dialects differ in more than spelling. "%" is the remainder, not a
// percentage. A minus sign applies after "^", so -2^2 is -4, where Excel has
// 4. "a^b^c" groups from the right. And text is compared with its case.
func excelFormula(formula string) (string, bool) {
	body, ok := strings.CutPrefix(formula, "=")
	if !ok || utf8.RuneCountInString(body) > maxFormulaText {
		return "", false
	}
	p := formulaParser{rest: body}
	p.next()
	root, err := p.comparison()
	if err != nil || p.kind != endToken || root.cells || utf8.RuneCountInString(root.text) > maxFormulaText {
		return "", false
	}
	return root.text, true
}

type tokenKind int

const (
	endToken tokenKind = iota
	numberToken
	textToken
	wordToken
	symbolToken
	badToken
)

// formulaParser reads a formula by the editor's grammar
// (packages/quark_formula) and writes it in Excel's as it goes.
type formulaParser struct {
	rest  string
	kind  tokenKind
	text  string
	depth int
}

// next reads the token at the start of rest.
func (p *formulaParser) next() {
	p.rest = strings.TrimLeftFunc(p.rest, unicode.IsSpace)
	if p.rest == "" {
		p.kind, p.text = endToken, ""
		return
	}
	c := p.rest[0]
	switch {
	case isDigit(c) || c == '.':
		p.take(numberToken, numberLength(p.rest))
	case isWordStart(c):
		n := 1
		for n < len(p.rest) && (isWordStart(p.rest[n]) || isDigit(p.rest[n])) {
			n++
		}
		p.take(wordToken, n)
		p.text = strings.ToUpper(p.text)
	case c == '"':
		p.take(textToken, textLength(p.rest))
	case len(p.rest) > 1 && strings.Contains(" == != <> <= >= ", " "+p.rest[:2]+" "):
		p.take(symbolToken, 2)
	case strings.IndexByte("+-*/%^(),:<>", c) >= 0:
		p.take(symbolToken, 1)
	default:
		p.take(badToken, 0)
	}
}

// take makes the first n bytes the current token. None is a token that could
// not be read.
func (p *formulaParser) take(kind tokenKind, n int) {
	if n == 0 {
		kind, n = badToken, len(p.rest)
	}
	p.kind, p.text, p.rest = kind, p.rest[:n], p.rest[n:]
}

// symbol reports whether the current token is one of the symbols, and which.
func (p *formulaParser) symbol(symbols ...string) (string, bool) {
	if p.kind == symbolToken {
		for _, s := range symbols {
			if p.text == s {
				return s, true
			}
		}
	}
	return "", false
}

// binary reads operands joined by any of the symbols, from the left.
func (p *formulaParser) binary(
	operand func() (piece, error), join func(op string, left, right piece) piece, symbols ...string,
) (piece, error) {
	left, err := operand()
	if err != nil {
		return piece{}, err
	}
	for {
		op, ok := p.symbol(symbols...)
		if !ok {
			return left, nil
		}
		p.next()
		right, err := operand()
		if err != nil {
			return piece{}, err
		}
		if left.cells || right.cells {
			return piece{}, errFormula
		}
		left = join(op, left, right)
	}
}

func (p *formulaParser) comparison() (piece, error) {
	return p.binary(p.addition, compare, "==", "!=", "<>", "<", "<=", ">", ">=")
}

func (p *formulaParser) addition() (piece, error) {
	return p.binary(p.term, func(op string, left, right piece) piece {
		return join(left, op, right, bindAdd)
	}, "+", "-")
}

func (p *formulaParser) term() (piece, error) {
	return p.binary(p.sign, func(op string, left, right piece) piece {
		if op == "%" {
			return remainder(left, right)
		}
		return join(left, op, right, bindMultiply)
	}, "*", "/", "%")
}

func (p *formulaParser) sign() (piece, error) {
	op, ok := p.symbol("+", "-")
	if !ok {
		return p.power()
	}
	// Every way a formula nests passes through here or through primary.
	if p.depth++; p.depth > maxFormulaDepth {
		return piece{}, errFormula
	}
	defer func() { p.depth-- }()
	p.next()
	operand, err := p.sign()
	if err != nil || operand.cells {
		return piece{}, errFormula
	}
	return piece{text: op + operand.within(bindWhole), bind: bindSign}, nil
}

func (p *formulaParser) power() (piece, error) {
	base, err := p.primary()
	if err != nil {
		return piece{}, err
	}
	if _, ok := p.symbol("^"); !ok {
		return base, nil
	}
	p.next()
	exponent, err := p.sign()
	if err != nil || base.cells || exponent.cells {
		return piece{}, errFormula
	}
	return piece{text: base.within(bindWhole) + "^" + exponent.within(bindWhole), bind: bindPower}, nil
}

func (p *formulaParser) primary() (piece, error) {
	if p.depth++; p.depth > maxFormulaDepth {
		return piece{}, errFormula
	}
	defer func() { p.depth-- }()

	kind, text := p.kind, p.text
	switch kind {
	case numberToken:
		p.next()
		value, err := strconv.ParseFloat(text, 64)
		if err != nil || math.IsInf(value, 0) {
			return piece{}, errFormula
		}
		return piece{text: strconv.FormatFloat(value, 'G', -1, 64), bind: bindWhole}, nil
	case textToken:
		p.next()
		if utf8.RuneCountInString(text) > maxFormulaString {
			return piece{}, errFormula
		}
		return piece{text: text, bind: bindWhole, quoted: true}, nil
	case symbolToken:
		if text != "(" {
			return piece{}, errFormula
		}
		p.next()
		inner, err := p.comparison()
		if err != nil {
			return piece{}, err
		}
		return inner, p.expect(")")
	case wordToken:
		p.next()
		return p.word(text)
	}
	return piece{}, errFormula
}

// expect reads past symbol, which has to come next.
func (p *formulaParser) expect(symbol string) error {
	if _, ok := p.symbol(symbol); !ok {
		return errFormula
	}
	p.next()
	return nil
}

// word is what a name turns out to be: TRUE or FALSE, a cell, a range, or a
// call.
func (p *formulaParser) word(text string) (piece, error) {
	if text == "TRUE" || text == "FALSE" {
		return piece{text: text, bind: bindWhole}, nil
	}
	if editorRef.MatchString(strings.ReplaceAll(text, "$", "")) {
		start, err := cellRef(text)
		if err != nil {
			return piece{}, err
		}
		if _, ok := p.symbol(":"); !ok {
			return piece{text: start, bind: bindWhole, ref: true}, nil
		}
		p.next()
		if p.kind != wordToken {
			return piece{}, errFormula
		}
		end, err := cellRef(p.text)
		if err != nil {
			return piece{}, err
		}
		p.next()
		return piece{text: start + ":" + end, bind: bindWhole, cells: true}, nil
	}

	function, ok := formulaFunctions[text]
	if !ok {
		return piece{}, errFormula
	}
	args, err := p.arguments()
	if err != nil {
		return piece{}, err
	}
	if len(args) < function.least || len(args) > function.most {
		return piece{}, errFormula
	}
	for _, arg := range args {
		if arg.cells && !function.ranges {
			return piece{}, errFormula
		}
	}
	if function.write != nil {
		return function.write(args)
	}
	return call(text, args), nil
}

// arguments reads a call's arguments, parentheses and all.
func (p *formulaParser) arguments() ([]piece, error) {
	if err := p.expect("("); err != nil {
		return nil, err
	}
	var args []piece
	for {
		arg, err := p.comparison()
		if err != nil {
			return nil, err
		}
		args = append(args, arg)
		if _, ok := p.symbol(","); !ok {
			return args, p.expect(")")
		}
		p.next()
	}
}

// within is the piece as an operand that needs it to bind at least as tightly
// as bind.
func (e piece) within(bind int) string {
	if e.bind < bind {
		return "(" + e.text + ")"
	}
	return e.text
}

// join writes an operator that groups from the left.
func join(left piece, op string, right piece, bind int) piece {
	return piece{text: left.within(bind) + op + right.within(bind+1), bind: bind}
}

func call(name string, args []piece) piece {
	texts := make([]string, len(args))
	for i, arg := range args {
		texts[i] = arg.text
	}
	return piece{text: name + "(" + strings.Join(texts, ",") + ")", bind: bindWhole}
}

// remainder is the editor's "%" and MOD, which is never negative. Excel's
// takes the sign of what it divides by.
func remainder(left, right piece) piece {
	return call("MOD", []piece{left, call("ABS", []piece{right})})
}

// compare writes a comparison. Excel's "=" ignores case, so a comparison with
// quoted text goes through EXACT.
func compare(op string, left, right piece) piece {
	switch op {
	case "==":
		op = "="
	case "!=":
		op = "<>"
	}
	if (left.quoted || right.quoted) && (op == "=" || op == "<>") {
		same := call("EXACT", []piece{left, right})
		if op == "<>" {
			return call("NOT", []piece{same})
		}
		return same
	}
	return join(left, op, right, bindCompare)
}

// cellRef is an upper-case reference as Excel writes it, "$" kept. It fails
// on a cell past the edge of an Excel sheet.
func cellRef(text string) (string, error) {
	m := excelRef.FindStringSubmatch(text)
	if m == nil {
		return "", errFormula
	}
	column := 0
	for _, letter := range m[1] {
		column = column*26 + int(letter-'A') + 1
	}
	row, err := strconv.Atoi(m[2])
	if err != nil || row > maxExcelRow || column > maxExcelColumn {
		return "", errFormula
	}
	return text, nil
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

func isWordStart(c byte) bool {
	return c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c == '_' || c == '$'
}

// numberLength is how many bytes of s its leading number takes, 0 when it is
// not one.
func numberLength(s string) int {
	digits := func(i int) int {
		for i < len(s) && isDigit(s[i]) {
			i++
		}
		return i
	}
	end := digits(0)
	if end < len(s) && s[end] == '.' {
		end = digits(end + 1)
		if end == 1 {
			return 0
		}
	}
	if end < len(s) && (s[end] == 'e' || s[end] == 'E') {
		start := end + 1
		if start < len(s) && (s[start] == '+' || s[start] == '-') {
			start++
		}
		stop := digits(start)
		if stop == start {
			return 0
		}
		end = stop
	}
	return end
}

// textLength is how many bytes of s its leading quoted text takes, quotes
// included, 0 when it never ends. A doubled quote is one inside the text.
func textLength(s string) int {
	for i := 1; i < len(s); i++ {
		if s[i] != '"' {
			continue
		}
		if i+1 < len(s) && s[i+1] == '"' {
			i++
			continue
		}
		return i + 1
	}
	return 0
}
