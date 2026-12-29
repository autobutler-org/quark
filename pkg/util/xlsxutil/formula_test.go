package xlsxutil

// cspell:ignore xlfn XFD NOSUCH été

import (
	"strings"
	"testing"
)

func TestExcelFormula(t *testing.T) {
	t.Parallel()
	for formula, want := range map[string]string{
		"=SUM(A1:A3)":              "SUM(A1:A3)",
		"= sum( $a$1 : a3 , 2 )":   "SUM($A$1:A3,2)",
		"=(A1+A2)*3":               "(A1+A2)*3",
		"=A1+(A2*3)":               "A1+A2*3",
		"=A1-(A2-A3)":              "A1-(A2-A3)",
		"=.5+1e3":                  "0.5+1000",
		"=A1*-B1":                  "A1*(-B1)",
		"=-2^2":                    "-(2^2)",
		"=2^3^2":                   "2^(3^2)",
		"=(-2)^2":                  "(-2)^2",
		"=7%3":                     "MOD(7,ABS(3))",
		"=MOD(A1,B1)":              "MOD(A1,ABS(B1))",
		"=A1==B1":                  "A1=B1",
		"=A1!=B1":                  "A1<>B1",
		"=A1<>B1":                  "A1<>B1",
		`=IF(A1=="Yes",1,0)`:       `IF(EXACT(A1,"Yes"),1,0)`,
		`=A1!="say ""hi"""`:        `NOT(EXACT(A1,"say ""hi"""))`,
		"=(A1>1)==TRUE":            "A1>1=TRUE",
		"=ROUND(A1)":               "ROUND(A1,0)",
		"=FLOOR(A1)":               "INT(A1)",
		"=CEILING(A1/2)":           "-INT(-(A1/2))",
		`=CONCAT(A1," & ",B1)`:     `CONCATENATE(A1," & ",B1)`,
		"=CONCAT(A1:B1)":           "_xlfn.CONCAT(A1:B1)",
		`=COUNTIF(A1:A9,"==3")`:    `COUNTIF(A1:A9,"=3")`,
		`=COUNTIF(A1:A9,">3")`:     `COUNTIF(A1:A9,">3")`,
		"=IFERROR(A1/B1,\"none\")": `IFERROR(A1/B1,"none")`,
		"=XFD1048576":              "XFD1048576",
	} {
		if got, ok := excelFormula(formula); !ok || got != want {
			t.Errorf("excelFormula(%s) = %s, %t, want %s", formula, got, ok, want)
		}
	}
}

// Excel will not open a workbook with a formula it cannot read, so what has no
// counterpart is refused.
func TestExcelFormulaRefusesWhatExcelWouldNot(t *testing.T) {
	t.Parallel()
	for _, formula := range []string{
		"SUM(A1)", "=", "=1+", "=(1", "=1)", "=1 2", "=A1:A2", "=A1:A2+1", "=-A1:A2",
		"=NOSUCH(1)", "=SUM", "=SUM()", "=IF(A1,1)", "=ABS(A1:A2)", "=COUNTIF(5,1)",
		`="open`, `=COUNTIF(A1:A9,"!=x")`, `=COUNTIF(A1:A9,"<>3")`, "=1.e", "=.", "=1e999", "=Sheet2!A1", "=A1=B1", "=XFE1", "=A1048577", "=A0",
		"=été(1)", "=SUM(A1,)",
		`="` + strings.Repeat("x", 300) + `"`,
		"=" + strings.Repeat("(", 5000) + "1" + strings.Repeat(")", 5000),
		"=" + strings.Repeat("-", 5000) + "1",
		"=1" + strings.Repeat("^1", 4000),
		"=1" + strings.Repeat("+1", 9000),
	} {
		if got, ok := excelFormula(formula); ok {
			t.Errorf("excelFormula(%.40s) = %.40s, want it refused", formula, got)
		}
	}
}

func TestExportQsheetWritesFormulas(t *testing.T) {
	t.Parallel()
	book, _ := export(t, `{"tabs":[{"name":"S","data":{"rows":[
		["2","3","=SUM(A1:B1)","=A1>B1","=CONCAT(\"a<\",A1)","=A1/0","=NOSUCH(1)","=C1","=NOSUCH(2)","=I1"]
	]},"results":[
		{"row":0,"col":2,"value":5},{"row":0,"col":3,"value":false},{"row":0,"col":4,"value":"a<2"},
		{"row":0,"col":5,"error":"#DIV/0!"},{"row":0,"col":6,"error":"#NAME?"},
		{"row":0,"col":9,"error":"#REF!"},{"row":0,"col":0,"value":99}
	]}]}`)
	sheet := readPart(t, book, "xl/worksheets/sheet1.xml")
	for _, want := range []string{
		`<c r="A1"><v>2</v></c>`,
		`<c r="C1"><f>SUM(A1:B1)</f><v>5</v></c>`,
		`<c r="D1" t="b"><f>A1&gt;B1</f><v>0</v></c>`,
		`<c r="E1" t="str"><f>CONCATENATE(&#34;a&lt;&#34;,A1)</f><v>a&lt;2</v></c>`,
		`<c r="F1" t="e"><f>A1/0</f><v>#DIV/0!</v></c>`,
		// Excel has no such function: the result alone, or the text.
		`<c r="G1" t="e"><v>#NAME?</v></c>`,
		`<c r="I1" t="inlineStr"><is><t xml:space="preserve">=NOSUCH(2)</t></is></c>`,
		// A sheet saved before results were: Excel calculates it.
		`<c r="H1"><f>C1</f></c>`,
		`<c r="J1" t="e"><v>#REF!</v></c>`,
	} {
		if !strings.Contains(sheet, want) {
			t.Errorf("sheet lacks %s:\n%s", want, sheet)
		}
	}
	if workbook := readPart(t, book, "xl/workbook.xml"); !strings.Contains(workbook, `fullCalcOnLoad="1"`) {
		t.Errorf("the workbook does not calculate on opening:\n%s", workbook)
	}
}

func FuzzExcelFormula(f *testing.F) {
	f.Add(`=IF(A1=="x",SUM(A1:B2)%3,-2^.5)`)
	f.Fuzz(func(t *testing.T, formula string) {
		got, ok := excelFormula(formula)
		if ok && (got == "" || strings.Count(got, "(") < strings.Count(got, ")") && !strings.Contains(got, `"`)) {
			t.Errorf("excelFormula(%q) = %q", formula, got)
		}
	})
}
