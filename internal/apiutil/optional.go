package apiutil

import (
	"bytes"
	"encoding/json"

	"github.com/danielgtaylor/huma/v2"
)

// OptionalNullableString distinguishes an omitted JSON field from an explicit
// null or string value so partial PATCH/PUT payloads can clear or preserve a
// stored preference (#4120, #4662).
type OptionalNullableString struct {
	Set   bool
	Value *string
}

// UnmarshalJSON records that the field was present in JSON and decodes null or
// a string into Value.
func (o *OptionalNullableString) UnmarshalJSON(data []byte) error {
	o.Set = true
	if bytes.Equal(bytes.TrimSpace(data), []byte("null")) {
		o.Value = nil
		return nil
	}
	var s string
	if err := json.Unmarshal(data, &s); err != nil {
		return err
	}
	o.Value = &s
	return nil
}

// Schema describes OptionalNullableString for OpenAPI 3.1 as a nullable string.
func (o OptionalNullableString) Schema(_ huma.Registry) *huma.Schema {
	return &huma.Schema{
		Type:     huma.TypeString,
		Nullable: true,
	}
}

// OptionalStringSlice distinguishes an omitted JSON field from an explicit
// null or array of strings (#4662). An explicit null decodes as an empty
// non-nil slice so callers can clear an ordered list uniformly.
type OptionalStringSlice struct {
	Set   bool
	Value []string
}

// UnmarshalJSON records that the field was present in JSON and decodes null or
// a JSON string array into Value.
func (o *OptionalStringSlice) UnmarshalJSON(data []byte) error {
	o.Set = true
	if bytes.Equal(bytes.TrimSpace(data), []byte("null")) {
		o.Value = []string{}
		return nil
	}
	var arr []string
	if err := json.Unmarshal(data, &arr); err != nil {
		return err
	}
	if arr == nil {
		arr = []string{}
	}
	o.Value = arr
	return nil
}

// Schema describes OptionalStringSlice for OpenAPI 3.1 as a nullable array of
// strings.
func (o OptionalStringSlice) Schema(_ huma.Registry) *huma.Schema {
	return &huma.Schema{
		Type:     huma.TypeArray,
		Nullable: true,
		Items:    &huma.Schema{Type: huma.TypeString},
	}
}
