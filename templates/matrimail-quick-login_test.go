package connector

import "testing"

func TestQuickLoginArgs(t *testing.T) {
	tests := []struct {
		args     string
		password string
	}{
		{`email:pilot@example.test password:test-password`, "test-password"},
		{`email:pilot@example.test password:"with spaces"`, "with spaces"},
		{`email:pilot@example.test password:säkert`, "säkert"},
	}
	for _, tt := range tests {
		email, password, err := parseLoginArgs(tt.args)
		if err != nil || email != "pilot@example.test" || password != tt.password {
			t.Errorf("parseLoginArgs(%q) = %q, %q, %v", tt.args, email, password, err)
		}
	}
}
