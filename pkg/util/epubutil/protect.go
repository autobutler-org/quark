package epubutil

// cspell:ignore epubutil

import (
	"encoding/xml"
	"errors"
	"io"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// fontObfuscation is the algorithms that only obfuscate an embedded font.
// Embedded fonts are never used, so a font obfuscated with one of them
// leaves the book readable.
var fontObfuscation = map[string]bool{
	"http://www.idpf.org/2008/embedding": true,
	"http://ns.adobe.com/pdf/enc#RC":     true,
}

// protected reports DRM: a rights.xml, or an encryption.xml that encrypts
// something other than an obfuscated font. An encryption.xml that cannot be
// read is taken as protecting the book.
func protected(pkg *officezip.Package) bool {
	if pkg.Has(rightsPart) {
		return true
	}
	if !pkg.Has(encryptionPart) {
		return false
	}
	dec, err := pkg.XML(encryptionPart)
	if err != nil {
		return true
	}
	defer func() { _ = dec.Close() }()
	// inData is inside an <EncryptedData>, and method whether it has
	// named its algorithm yet.
	var inData, method bool
	for {
		tok, err := dec.Token()
		if errors.Is(err, io.EOF) {
			return false
		}
		if err != nil {
			return true
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "EncryptedData":
				inData, method = true, false
			case "EncryptionMethod":
				if inData && !method {
					if !fontObfuscation[attr(t, "Algorithm")] {
						return true
					}
					method = true
				}
			}
		case xml.EndElement:
			if t.Name.Local == "EncryptedData" {
				if !method {
					// Encrypted data that names no algorithm is still
					// encrypted.
					return true
				}
				inData = false
			}
		}
	}
}
