package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha512"
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const (
	mit = "MIT License\n\nCopyright (c) %s\n\nPermission is hereby granted, free of charge, to any person obtaining a copy\n"
	gpl = "GNU GENERAL PUBLIC LICENSE\nVersion 3, 29 June 2007\n"
)

// tarball is an npm package with the files given.
func tarball(t *testing.T, files map[string]string) []byte {
	t.Helper()
	var b bytes.Buffer
	gz := gzip.NewWriter(&b)
	tw := tar.NewWriter(gz)
	for name, body := range files {
		if err := tw.WriteHeader(&tar.Header{Name: "package/" + name, Typeflag: tar.TypeReg, Mode: 0o644, Size: int64(len(body))}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(body)); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func lockLine(name, license, more string, tgz []byte) string {
	sum := sha512.Sum512(tgz)
	return fmt.Sprintf(`"node_modules/%s": {"version": "1.0.0", "resolved": "https://npm/%s", "integrity": "sha512-%s", "license": %q%s}`,
		name, name, base64.StdEncoding.EncodeToString(sum[:]), license, more)
}

// repo writes a program (example.com/us/demo) that links a module of ours
// (example.com/us/lib) and one of someone else's (other.org/dep), and embeds a
// page bundle, a second program and a copied file. changed replaces files.
func repo(t *testing.T, changed map[string]string) (packages map[string][]byte) {
	t.Helper()
	packages = map[string][]byte{
		// Its script holds a package that the lockfile has only as a dev one.
		"shipped": tarball(t, map[string]string{
			"LICENSE":    fmt.Sprintf(mit, "Shipped"),
			"dist/x.mjs": "// ../../node_modules/.pnpm/@in+side@2.0.0_peer@1.0.0/node_modules/@in/side/a.js\n// ../../node_modules/.pnpm/tool@1.0.0/node_modules/tool/a.js\n",
		}),
		"@in/side/-/side-2.0.0.tgz": tarball(t, map[string]string{"LICENSE": fmt.Sprintf(mit, "Inside")}),
		"tool/-/tool-1.0.0.tgz":     tarball(t, map[string]string{"LICENSE": fmt.Sprintf(mit, "Tool")}),
		"@s/bare":                   tarball(t, map[string]string{"index.js": ""}),
		"tool":                      tarball(t, map[string]string{"LICENSE": fmt.Sprintf(mit, "Tool")}),
	}
	files := map[string]string{
		"demo/go.mod": "module example.com/us/demo\n\ngo 1.22\n\nrequire (\n\texample.com/us/lib v0.1.0\n\tother.org/dep v1.2.3\n\tother.org/unused v1.0.0\n\tother.org/inner v1.0.0\n)\n" +
			"replace (\n\texample.com/us/lib => ../lib\n\tother.org/dep => ../dep\n\tother.org/unused => ../unused\n\tother.org/inner => ../inner\n)\n",
		"demo/cmd/demo/main.go":  "package main\n\nimport (\n\t_ \"example.com/us/demo/page\"\n\t_ \"example.com/us/lib/kit\"\n\t_ \"other.org/dep/sub\"\n)\n\nfunc main() {}\n",
		"demo/cmd/inner/main.go": "//go:build inner\n\npackage main\n\nimport _ \"other.org/inner\"\n\nfunc main() {}\n",
		"demo/page/page.go":      "package page\n",
		"demo/bare.txt":          fmt.Sprintf(mit, "Bare"),
		"demo/web/package-lock.json": `{"packages": {"": {}, ` + strings.Join([]string{
			lockLine("shipped", "MIT", "", packages["shipped"]),
			lockLine("@s/bare", "MIT", "", packages["@s/bare"]),
			lockLine("tool", "MIT", `, "dev": true`, packages["tool"]),
			lockLine("lint", "MIT", `, "dev": true`, packages["tool"]),
		}, ", ") + `}}`,
		"demo/third-party.json": `{"embedded": [
			{"package": "page", "npm": "web/package-lock.json", "licenses": {"@s/*": "bare.txt"}},
			{"package": "page", "go": "./cmd/inner", "tags": "inner", "target": "linux/arm64"}]}`,
		"lib/go.mod":           "module example.com/us/lib\n\ngo 1.22\n",
		"lib/LICENSE":          "ours, not open source",
		"lib/kit/kit.go":       "package kit\n",
		"lib/other/other.go":   "package other\n",
		"lib/kit/LICENSE.icon": fmt.Sprintf(mit, "Icons"),
		"lib/third-party.json": `{"embedded": [
			{"package": "kit", "name": "icons", "version": "4.5", "license": "kit/LICENSE.icon"},
			{"package": "other", "name": "not linked", "license": "kit/LICENSE.icon"}]}`,
		"dep/go.mod":         "module other.org/dep\n\ngo 1.22\n",
		"dep/LICENSE":        fmt.Sprintf(mit, "Dep"),
		"dep/NOTICE":         "Dep's notice",
		"dep/sub/sub.go":     "package sub\n",
		"dep/sub/LICENSE_V8": fmt.Sprintf(mit, "Copied into dep"),
		"dep/cmd/cmd.go":     "package cmd\n",
		"dep/cmd/COPYING":    gpl,
		"unused/go.mod":      "module other.org/unused\n\ngo 1.22\n",
		"unused/unused.go":   "package unused\n",
		"inner/go.mod":       "module other.org/inner\n\ngo 1.22\n",
		"inner/inner.go":     "package inner\n",
		"inner/LICENSE":      fmt.Sprintf(mit, "Inner"),
	}
	for name, body := range changed {
		files[name] = body
	}
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for name, body := range files {
		p := filepath.Join(root, name)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if body == "" {
			continue
		}
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Chdir(filepath.Join(root, "demo"))
	t.Setenv("GOFLAGS", "-mod=mod")
	t.Setenv("GOPROXY", "off")
	t.Setenv("GOWORK", "off")
	return packages
}

func collect(packages map[string][]byte) (*collector, error) {
	c := &collector{components: map[string]component{}, builds: map[string]bool{}, fetch: func(url string) ([]byte, error) {
		return packages[strings.TrimPrefix(strings.TrimPrefix(url, "https://npm/"), "https://registry.npmjs.org/")], nil
	}}
	return c, c.run("./cmd/demo", "")
}

func TestNoticesHoldWhatTheBinaryHoldsAndNothingElse(t *testing.T) {
	c, err := collect(repo(t, nil))
	if err != nil || len(c.problems) > 0 {
		t.Fatalf("err %v, problems %q", err, c.problems)
	}
	got := c.render("demo", "1.2.3")
	for _, want := range []string{
		"Third-party notices for demo 1.2.3\n", "\n  Go 1.", "The Go Authors",
		"\n  other.org/dep v1.2.3\n", "Copyright (c) Dep", "Dep's notice", "Copyright (c) Copied into dep",
		"\n  icons 4.5\n", "Copyright (c) Icons",
		"\n  shipped 1.0.0\n", "Copyright (c) Shipped",
		"\n  @s/bare 1.0.0\n", "Copyright (c) Bare",
		"\n  @in/side 2.0.0\n", "Copyright (c) Inside", "\n  tool 1.0.0\n",
		"\n  other.org/inner v1.0.0\n", "Copyright (c) Inner",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("no %q in:\n%s", want, got)
		}
	}
	for _, not := range []string{"unused", "lint", "not linked", "example.com/us", "GNU"} {
		if strings.Contains(got, not) {
			t.Errorf("%q is in:\n%s", not, got)
		}
	}
}

func TestAComponentWeMayNotShipStopsTheReleaseByName(t *testing.T) {
	for name, tc := range map[string]struct {
		changed map[string]string
		want    string
	}{
		"no license":           {map[string]string{"dep/LICENSE": "", "dep/NOTICE": "", "dep/sub/LICENSE_V8": ""}, "other.org/dep v1.2.3: no license text found"},
		"GPL":                  {map[string]string{"dep/LICENSE": gpl}, "other.org/dep v1.2.3: we may not ship it"},
		"unknown license":      {map[string]string{"inner/LICENSE": "Ask us first."}, "other.org/inner v1.0.0: not a license we know we may ship"},
		"npm without a text":   {map[string]string{"demo/third-party.json": `{"embedded": [{"package": "page", "npm": "web/package-lock.json"}]}`}, "@s/bare 1.0.0: no license text found"},
		"a lockfile not named": {map[string]string{"demo/third-party.json": `{"embedded": []}`}, "web/package-lock.json has dependencies and no entry"},
		"a folder that moved":  {map[string]string{"lib/third-party.json": `{"embedded": [{"package": "gone", "name": "icons", "license": "kit/LICENSE.icon"}]}`}, `package "gone" is not a folder`},
	} {
		t.Run(name, func(t *testing.T) {
			c, err := collect(repo(t, tc.changed))
			if err != nil {
				t.Fatal(err)
			}
			if got := strings.Join(c.problems, "\n"); !strings.Contains(got, tc.want) {
				t.Errorf("problems %q, want %q", got, tc.want)
			}
		})
	}
}

func TestAnNPMPackageOtherThanTheLockfilesIsRefused(t *testing.T) {
	packages := repo(t, nil)
	packages["shipped"] = tarball(t, map[string]string{"LICENSE": fmt.Sprintf(mit, "Someone else")})
	if _, err := collect(packages); err == nil || !strings.Contains(err.Error(), "is not the file") {
		t.Errorf("err = %v", err)
	}
}

func TestDeclaredLicenses(t *testing.T) {
	for expr, want := range map[string]bool{
		"MIT": true, "(MPL-2.0 OR Apache-2.0)": true, "MIT AND ISC": true,
		"GPL-3.0": false, "MPL-2.0": false, "MIT AND GPL-3.0": false, "CC-BY-NC-4.0": false,
		"MIT AND (GPL-3.0 OR ISC)": false,
	} {
		if got := allowed(expr); got != want {
			t.Errorf("allowed(%q) = %v", expr, got)
		}
	}
}
