package apiutil

import (
	"encoding/json"
	"slices"
	"testing"
)

func TestOptionalNullableString_UnmarshalJSON(t *testing.T) {
	type payload struct {
		Field OptionalNullableString `json:"field"`
	}

	var omitted payload
	if err := json.Unmarshal([]byte(`{}`), &omitted); err != nil {
		t.Fatal(err)
	}
	if omitted.Field.Set || omitted.Field.Value != nil {
		t.Errorf("omitted = %+v, want Set=false Value=nil", omitted.Field)
	}

	var explicitNull payload
	if err := json.Unmarshal([]byte(`{"field":null}`), &explicitNull); err != nil {
		t.Fatal(err)
	}
	if !explicitNull.Field.Set || explicitNull.Field.Value != nil {
		t.Errorf("null = %+v, want Set=true Value=nil", explicitNull.Field)
	}

	var explicitStr payload
	if err := json.Unmarshal([]byte(`{"field":"chat"}`), &explicitStr); err != nil {
		t.Fatal(err)
	}
	if !explicitStr.Field.Set || explicitStr.Field.Value == nil || *explicitStr.Field.Value != "chat" {
		t.Errorf("string = %+v, want Set=true Value=chat", explicitStr.Field)
	}

	var invalid payload
	if err := json.Unmarshal([]byte(`{"field":123}`), &invalid); err == nil {
		t.Error("non-string should fail JSON unmarshal")
	}
}

func TestOptionalStringSlice_UnmarshalJSON(t *testing.T) {
	type payload struct {
		Field OptionalStringSlice `json:"field"`
	}

	var omitted payload
	if err := json.Unmarshal([]byte(`{}`), &omitted); err != nil {
		t.Fatal(err)
	}
	if omitted.Field.Set || omitted.Field.Value != nil {
		t.Errorf("omitted = %+v, want Set=false Value=nil", omitted.Field)
	}

	var explicitNull payload
	if err := json.Unmarshal([]byte(`{"field":null}`), &explicitNull); err != nil {
		t.Fatal(err)
	}
	if !explicitNull.Field.Set || explicitNull.Field.Value == nil || len(explicitNull.Field.Value) != 0 {
		t.Errorf("null = %+v, want Set=true empty non-nil slice", explicitNull.Field)
	}

	var explicitEmpty payload
	if err := json.Unmarshal([]byte(`{"field":[]}`), &explicitEmpty); err != nil {
		t.Fatal(err)
	}
	if !explicitEmpty.Field.Set || explicitEmpty.Field.Value == nil || len(explicitEmpty.Field.Value) != 0 {
		t.Errorf("empty = %+v, want Set=true empty non-nil slice", explicitEmpty.Field)
	}

	var explicitValues payload
	if err := json.Unmarshal([]byte(`{"field":["chat","photos"]}`), &explicitValues); err != nil {
		t.Fatal(err)
	}
	if !explicitValues.Field.Set || !slices.Equal(explicitValues.Field.Value, []string{"chat", "photos"}) {
		t.Errorf("values = %+v, want Set=true [chat photos]", explicitValues.Field)
	}

	var invalid payload
	if err := json.Unmarshal([]byte(`{"field":"chat"}`), &invalid); err == nil {
		t.Error("non-array should fail JSON unmarshal")
	}
}
