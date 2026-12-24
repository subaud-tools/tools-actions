// Command notices writes THIRD-PARTY-NOTICES.txt for one built Go binary: the
// name, version and full license text of everything in it that someone else
// wrote. go-release runs it for every binary and target, from the repo's root,
// with the GOOS, GOARCH, CGO_ENABLED and tags of the build.
//
//	notices -name kempt -version 1.2.3 [-tags t] -o FILE ./cmd/kempt
//
// It lists the Go modules whose packages the binary links (go list -deps, never
// go.mod) and Go itself. A module under the main module's own owner
// (github.com/<owner>/) is ours: it gets no entry, but the third-party.json at
// its root says what it embeds that someone else wrote (see README.md).
//
// It exits 1, naming every one, when a component has no license text, a
// license it doesn't know may be shipped (GPL, AGPL and non-commercial are not
// on the list), or when one of our modules has a package-lock.json with
// dependencies that no third-party.json entry names.
package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

const listName = "third-party.json"

// component is one third-party thing in the binary.
type component struct {
	name, version string
	texts         []text
}

type text struct{ file, body string }

func (c component) id() string { return strings.TrimSpace(c.name + " " + c.version) }

// entry is one line of a repo's third-party.json: something a package of the
// repo embeds. Exactly one of npm, go and name says what.
type entry struct {
	// Package is the folder of the Go package that embeds it. The entry
	// counts only when the binary links that package.
	Package string `json:"package"`

	// NPM is a package-lock.json: every dependency in it that isn't a dev
	// one, or only Packages when given.
	NPM      string   `json:"npm"`
	Packages []string `json:"packages"`
	// Licenses gives the license file for npm packages that ship none, by
	// name or pattern ("@scope/*").
	Licenses map[string]string `json:"licenses"`

	// Go is a Go package whose build (or files) is embedded, with its own
	// tags and target ("linux/arm64"; the binary's when empty).
	Go     string `json:"go"`
	Tags   string `json:"tags"`
	Target string `json:"target"`

	// Name, Version and License (a file) are something copied by hand.
	Name    string `json:"name"`
	Version string `json:"version"`
	License string `json:"license"`
}

type module struct {
	Path, Version, Dir string
	Main               bool
}

type goPackage struct {
	ImportPath, Dir string
	Standard        bool
	Module          *module
}

type collector struct {
	owner      string // the main module's owner, "github.com/<owner>/"
	components map[string]component
	problems   []string
	builds     map[string]bool // go builds already collected
	fetch      func(url string) ([]byte, error)
}

func main() {
	name := flag.String("name", "", "the binary's name")
	version := flag.String("version", "", "its version")
	tags := flag.String("tags", "", "go build -tags value")
	out := flag.String("o", "", "the file to write")
	cache := flag.String("cache", "", "a folder that keeps npm downloads between runs")
	flag.Parse()
	if *name == "" || *out == "" || flag.NArg() != 1 {
		fmt.Fprintln(os.Stderr, "usage: notices -name NAME -version V [-tags T] -o FILE PACKAGE")
		os.Exit(2)
	}
	c := &collector{components: map[string]component{}, builds: map[string]bool{}, fetch: func(url string) ([]byte, error) { return cached(*cache, url) }}
	if err := c.run(flag.Arg(0), *tags); err != nil {
		fmt.Printf("::error::go-release: notices for %s: %v\n", *name, err)
		os.Exit(1)
	}
	if len(c.problems) > 0 {
		slices.Sort(c.problems)
		for _, p := range slices.Compact(c.problems) {
			fmt.Printf("::error::go-release: notices for %s: %s\n", *name, p)
		}
		os.Exit(1)
	}
	if err := os.MkdirAll(filepath.Dir(*out), 0o755); err != nil {
		fmt.Printf("::error::go-release: notices for %s: %v\n", *name, err)
		os.Exit(1)
	}
	if err := os.WriteFile(*out, []byte(c.render(*name, *version)), 0o644); err != nil {
		fmt.Printf("::error::go-release: notices for %s: %v\n", *name, err)
		os.Exit(1)
	}
	fmt.Printf("wrote %s (%d components)\n", *out, len(c.components))
}

func (c *collector) problem(format string, args ...any) {
	c.problems = append(c.problems, fmt.Sprintf(format, args...))
}

func (c *collector) run(pkg, tags string) error {
	mod, err := goOutput(nil, "list", "-m", "-f", "{{.Path}}")
	if err != nil {
		return err
	}
	c.owner = path.Dir(strings.TrimSpace(string(mod))) + "/"
	if err := c.goLicense(); err != nil {
		return err
	}
	return c.build(pkg, tags, os.Getenv("GOOS"), os.Getenv("GOARCH"))
}

// goLicense adds Go itself: its runtime and standard library are in every
// binary.
func (c *collector) goLicense() error {
	env, err := goOutput(nil, "env", "GOROOT", "GOVERSION")
	if err != nil {
		return err
	}
	root, version, _ := strings.Cut(strings.TrimSpace(string(env)), "\n")
	// Homebrew keeps LICENSE beside GOROOT, not in it.
	for _, dir := range []string{root, filepath.Dir(root)} {
		if body, err := os.ReadFile(filepath.Join(dir, "LICENSE")); err == nil {
			c.add(component{"Go", strings.TrimPrefix(version, "go"), []text{{"LICENSE", string(body)}}}, "")
			return nil
		}
	}
	return fmt.Errorf("no LICENSE in Go's own folder %s", root)
}

// build adds what one Go build links and embeds.
func (c *collector) build(pkg, tags, goos, goarch string) error {
	key := strings.Join([]string{pkg, tags, goos, goarch}, " ")
	if c.builds[key] {
		return nil
	}
	c.builds[key] = true
	args := []string{"list", "-deps", "-json=ImportPath,Dir,Standard,Module"}
	if tags != "" {
		args = append(args, "-tags", tags)
	}
	raw, err := goOutput([]string{"GOOS=" + goos, "GOARCH=" + goarch, "CGO_ENABLED=0"}, append(args, pkg)...)
	if err != nil {
		return err
	}
	linked := map[string]*module{}
	dirs := map[string][]string{} // module path: the folders of its linked packages
	for dec := json.NewDecoder(bytes.NewReader(raw)); ; {
		var p goPackage
		if err := dec.Decode(&p); errors.Is(err, io.EOF) {
			break
		} else if err != nil {
			return fmt.Errorf("go list: %w", err)
		}
		if p.Standard {
			continue
		}
		if p.Module == nil || p.Module.Dir == "" {
			return fmt.Errorf("go list names no module folder for %s", p.ImportPath)
		}
		linked[p.Module.Path] = p.Module
		dirs[p.Module.Path] = append(dirs[p.Module.Path], p.Dir)
	}
	for modPath, m := range linked {
		if m.Main || strings.HasPrefix(modPath, c.owner) {
			if err := c.ours(m, dirs[modPath], goos, goarch); err != nil {
				return err
			}
			continue
		}
		c.add(component{modPath, m.Version, moduleLicenses(m.Dir, dirs[modPath])}, "")
	}
	return nil
}

// ours adds what one of our own modules embeds, from its third-party.json.
func (c *collector) ours(m *module, linked []string, goos, goarch string) error {
	var list struct {
		Embedded []entry `json:"embedded"`
	}
	raw, err := os.ReadFile(filepath.Join(m.Dir, listName))
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	if err == nil {
		dec := json.NewDecoder(bytes.NewReader(raw))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&list); err != nil {
			return fmt.Errorf("%s's %s: %w", m.Path, listName, err)
		}
	}
	named := map[string]bool{}
	for _, e := range list.Embedded {
		if e.NPM != "" {
			named[filepath.Clean(e.NPM)] = true
		}
		dir := filepath.Join(m.Dir, e.Package)
		if fi, err := os.Stat(dir); e.Package == "" || err != nil || !fi.IsDir() {
			c.problem("%s's %s: package %q is not a folder", m.Path, listName, e.Package)
			continue
		}
		if !slices.Contains(linked, dir) {
			continue
		}
		switch {
		case e.NPM != "" && e.Go == "" && e.Name == "":
			if err := c.npm(m, e); err != nil {
				return err
			}
		case e.Go != "" && e.NPM == "" && e.Name == "":
			if !m.Main {
				return fmt.Errorf("%s's %s: a go entry works only in the repo being released", m.Path, listName)
			}
			targetOS, targetArch := goos, goarch
			if e.Target != "" {
				targetOS, targetArch, _ = strings.Cut(e.Target, "/")
			}
			if err := c.build(e.Go, e.Tags, targetOS, targetArch); err != nil {
				return err
			}
		case e.Name != "" && e.NPM == "" && e.Go == "":
			c.add(component{name: e.Name, version: e.Version, texts: c.ownFile(m, e.License)}, "")
		default:
			c.problem("%s's %s: the entry for package %q needs exactly one of npm, go and name", m.Path, listName, e.Package)
		}
	}
	return c.unnamedLocks(m, named)
}

func (c *collector) ownFile(m *module, file string) []text {
	if file == "" {
		return nil
	}
	body, err := os.ReadFile(filepath.Join(m.Dir, file))
	if err != nil {
		c.problem("%s's %s: %v", m.Path, listName, err)
		return nil
	}
	return []text{{path.Base(file), string(body)}}
}

// unnamedLocks reports a package-lock.json of ours that ships dependencies and
// that no entry names, so a new page bundle can't go out without its notices.
func (c *collector) unnamedLocks(m *module, named map[string]bool) error {
	return filepath.WalkDir(m.Dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if p != m.Dir && (d.Name() == "node_modules" || d.Name() == "testdata" || strings.HasPrefix(d.Name(), ".")) {
				return filepath.SkipDir
			}
			return nil
		}
		rel, err := filepath.Rel(m.Dir, p)
		if err != nil || d.Name() != "package-lock.json" || named[rel] {
			return err
		}
		pkgs, err := lockPackages(p)
		if err != nil {
			return err
		}
		if slices.ContainsFunc(pkgs, func(l lockPackage) bool { return !l.Dev }) {
			c.problem("%s has dependencies and no entry in %s's %s", rel, m.Path, listName)
		}
		return nil
	})
}

type lockPackage struct {
	Name      string `json:"name"`
	Version   string `json:"version"`
	Resolved  string `json:"resolved"`
	Integrity string `json:"integrity"`
	License   any    `json:"license"`
	Dev       bool   `json:"dev"`
	Optional  bool   `json:"optional"`
	Link      bool   `json:"link"`

	inside bool // found in another package's files, not in the lockfile
}

// lockPackages reads the packages a package-lock.json installs that a bundle
// could carry: not those of type declarations (@types/), which hold no code,
// nor optional ones, which npm may leave out of any install.
func lockPackages(file string) ([]lockPackage, error) {
	raw, err := os.ReadFile(file)
	if err != nil {
		return nil, err
	}
	var lock struct {
		Packages map[string]lockPackage `json:"packages"`
	}
	if err := json.Unmarshal(raw, &lock); err != nil {
		return nil, fmt.Errorf("%s: %w", file, err)
	}
	if lock.Packages == nil {
		return nil, fmt.Errorf("%s: no packages (lockfileVersion 2 or newer is needed)", file)
	}
	var pkgs []lockPackage
	for key, p := range lock.Packages {
		i := strings.LastIndex(key, "node_modules/")
		if i < 0 || p.Link || p.Optional {
			continue
		}
		if p.Name == "" {
			p.Name = key[i+len("node_modules/"):]
		}
		if !strings.HasPrefix(p.Name, "@types/") {
			pkgs = append(pkgs, p)
		}
	}
	slices.SortFunc(pkgs, func(a, b lockPackage) int { return strings.Compare(a.Name+" "+a.Version, b.Name+" "+b.Version) })
	return pkgs, nil
}

func (c *collector) npm(m *module, e entry) error {
	pkgs, err := lockPackages(filepath.Join(m.Dir, e.NPM))
	if err != nil {
		return err
	}
	for _, want := range e.Packages {
		if !slices.ContainsFunc(pkgs, func(p lockPackage) bool { return p.Name == want }) {
			c.problem("%s's %s names %s, which %s doesn't have", m.Path, listName, want, e.NPM)
		}
	}
	shipped := slices.DeleteFunc(pkgs, func(p lockPackage) bool {
		if len(e.Packages) > 0 {
			return !slices.Contains(e.Packages, p.Name)
		}
		return p.Dev
	})
	names := map[string]bool{}
	for _, p := range shipped {
		names[p.Name] = true
	}
	// The list grows: a package can hold others that no lockfile names.
	for i := 0; i < len(shipped); i++ {
		p := shipped[i]
		tgz, err := c.fetch(p.Resolved)
		if err != nil {
			return fmt.Errorf("%s %s: %w", p.Name, p.Version, err)
		}
		sum := sha512.Sum512(tgz)
		if !p.inside && p.Integrity != "sha512-"+base64.StdEncoding.EncodeToString(sum[:]) {
			return fmt.Errorf("%s %s: %s is not the file %s names", p.Name, p.Version, p.Resolved, e.NPM)
		}
		texts, inside, err := readPackage(tgz)
		if err != nil {
			return fmt.Errorf("%s %s: %w", p.Name, p.Version, err)
		}
		for pattern, file := range e.Licenses {
			if ok, _ := path.Match(pattern, p.Name); ok {
				texts = c.ownFile(m, file)
			}
		}
		declared, _ := p.License.(string)
		c.add(component{p.Name, p.Version, texts}, declared)
		for _, in := range inside {
			if !names[in.Name] && !slices.ContainsFunc(shipped, func(s lockPackage) bool { return s.Name == in.Name && s.Version == in.Version }) {
				shipped = append(shipped, in)
			}
		}
	}
	return nil
}

// cached is download, keeping each file in dir when there is one. The caller
// checks a package the lockfile names against it, kept or fresh; one found
// inside another's files has nothing to check against.
func cached(dir, url string) ([]byte, error) {
	if dir == "" {
		return download(url)
	}
	file := filepath.Join(dir, fmt.Sprintf("%x.tgz", sha256.Sum256([]byte(url))))
	if body, err := os.ReadFile(file); err == nil {
		return body, nil
	}
	body, err := download(url)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	tmp, err := os.CreateTemp(dir, "download-*")
	if err != nil {
		return nil, err
	}
	_, err = tmp.Write(body)
	if err := errors.Join(err, tmp.Close()); err != nil {
		return nil, err
	}
	return body, os.Rename(tmp.Name(), file)
}

func download(url string) ([]byte, error) {
	if !strings.HasPrefix(url, "https://") {
		return nil, fmt.Errorf("no https download in the lockfile (%q)", url)
	}
	client := &http.Client{Timeout: time.Minute}
	var last error
	for try := range 3 {
		time.Sleep(time.Duration(try) * 2 * time.Second)
		body, err := func() ([]byte, error) {
			resp, err := client.Get(url)
			if err != nil {
				return nil, err
			}
			defer func() { _ = resp.Body.Close() }()
			if resp.StatusCode != http.StatusOK {
				return nil, fmt.Errorf("GET %s: %s", url, resp.Status)
			}
			return io.ReadAll(resp.Body)
		}()
		if err == nil {
			return body, nil
		}
		last = err
	}
	return nil, last
}

// licenseName matches the files that carry a license or a notice; code and
// data named after one (license.go, licenses.json) don't.
var licenseName = regexp.MustCompile(`(?i)^(licen[cs]es?|copying|copyright|notices?|patents|unlicense|ofl|third[-_]?party.*)([-._].*)?$`)

func isLicenseFile(name string) bool {
	switch strings.ToLower(path.Ext(name)) {
	case ".go", ".js", ".mjs", ".cjs", ".ts", ".json", ".yml", ".yaml", ".html", ".svg", ".png":
		return false
	}
	return licenseName.MatchString(name)
}

func licenseFiles(dir string) []text {
	files, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var texts []text
	for _, f := range files {
		if f.IsDir() || !isLicenseFile(f.Name()) {
			continue
		}
		if body, err := os.ReadFile(filepath.Join(dir, f.Name())); err == nil {
			texts = append(texts, text{f.Name(), string(body)})
		}
	}
	return texts
}

// moduleLicenses reads the license files of a module's root and of every
// folder from there to a linked package: code copied into a module keeps its
// license beside it.
func moduleLicenses(root string, linked []string) []text {
	texts := licenseFiles(root)
	seen := map[string]bool{root: true}
	slices.Sort(linked)
	for _, dir := range linked {
		for d := dir; strings.HasPrefix(d, root) && !seen[d]; d = filepath.Dir(d) {
			seen[d] = true
			for _, t := range licenseFiles(d) {
				rel, _ := filepath.Rel(root, d)
				texts = append(texts, text{path.Join(filepath.ToSlash(rel), t.file), t.body})
			}
		}
	}
	return texts
}

// insidePackage matches the path pnpm gives a dependency, which bundlers leave
// in comments and source maps: mermaid's files hold langium, js-yaml and more
// that its package.json doesn't name as dependencies.
var insidePackage = regexp.MustCompile(`node_modules/\.pnpm/((?:@[\w.-]+\+)?[\w.-]+)@(\d+\.\d+\.\d+[0-9A-Za-z.-]*)[^/\s"']*/node_modules/`)

// readPackage reads an npm package's download: the license files at its top,
// and the other packages bundled into its scripts.
func readPackage(tgz []byte) (texts []text, inside []lockPackage, err error) {
	gz, err := gzip.NewReader(bytes.NewReader(tgz))
	if err != nil {
		return nil, nil, err
	}
	seen := map[string]bool{}
	for tr := tar.NewReader(gz); ; {
		h, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, nil, err
		}
		_, file, _ := strings.Cut(path.Clean(h.Name), "/")
		license := !strings.Contains(file, "/") && isLicenseFile(file)
		script := slices.Contains([]string{".js", ".mjs", ".cjs", ".map"}, path.Ext(file))
		if h.Typeflag != tar.TypeReg || !license && !script {
			continue
		}
		body, err := io.ReadAll(tr)
		if err != nil {
			return nil, nil, err
		}
		if license {
			texts = append(texts, text{file, string(body)})
			continue
		}
		for _, m := range insidePackage.FindAllSubmatch(body, -1) {
			name, version := strings.Replace(string(m[1]), "+", "/", 1), string(m[2])
			if seen[name+" "+version] {
				continue
			}
			seen[name+" "+version] = true
			inside = append(inside, lockPackage{
				Name: name, Version: version, inside: true,
				Resolved: fmt.Sprintf("https://registry.npmjs.org/%s/-/%s-%s.tgz", name, path.Base(name), version),
			})
		}
	}
	slices.SortFunc(texts, func(a, b text) int { return strings.Compare(a.file, b.file) })
	slices.SortFunc(inside, func(a, b lockPackage) int { return strings.Compare(a.Name+" "+a.Version, b.Name+" "+b.Version) })
	return texts, inside, nil
}

// mayShip holds the licenses we may ship in a closed program with their text
// beside it: the SPDX names npm packages declare, and words only that
// license's text has. Anything else stops the release until someone decides.
var mayShip = []struct {
	spdx  []string
	words string
}{
	{[]string{"MIT", "MIT-0"}, "permission is hereby granted, free of charge, to any person obtaining"},
	{[]string{"ISC", "0BSD"}, "permission to use, copy, modify, and"},
	{[]string{"BSD-2-Clause", "BSD-3-Clause"}, "redistribution and use in source and binary forms, with or without modification, are permitted"},
	{[]string{"Apache-2.0"}, "apache license version 2.0"},
	{[]string{"Unlicense"}, "this is free and unencumbered software released into the public domain"},
	{[]string{"Python-2.0"}, "python software foundation license version 2"},
	{[]string{"OFL-1.1"}, "sil open font license version 1.1"},
}

// mayNotShip matches a license's own title or grant, not a mention of it: the
// MPL's text names the GPL, and a dual license may offer it beside another.
var mayNotShip = regexp.MustCompile(`GNU (AFFERO |LESSER |LIBRARY )?GENERAL PUBLIC LICENSE|(?i:under the terms of the gnu |noncommercial|non-commercial purposes|commons clause|business source license|server side public license)`)

// add records a component, or the problem with its license. declared is the
// license an npm package names in its package.json.
func (c *collector) add(comp component, declared string) {
	if len(comp.texts) == 0 {
		c.problem("%s: no license text found (it declares %q)", comp.id(), declared)
		return
	}
	known := false
	for _, t := range comp.texts {
		body := strings.Join(strings.Fields(t.body), " ")
		if found := mayNotShip.FindString(body); found != "" {
			c.problem("%s: we may not ship it: %s says %q", comp.id(), t.file, found)
			return
		}
		lower := strings.ToLower(body)
		for _, l := range mayShip {
			known = known || strings.Contains(lower, l.words)
		}
	}
	if !known || declared != "" && !allowed(declared) {
		c.problem("%s: not a license we know we may ship (it declares %q)", comp.id(), declared)
		return
	}
	// The same module in a second build may link other folders of it.
	for _, t := range c.components[comp.id()].texts {
		if !slices.Contains(comp.texts, t) {
			comp.texts = append(comp.texts, t)
		}
	}
	c.components[comp.id()] = comp
}

// allowed reads an SPDX expression: every part of an AND, or one part of an
// OR. One that mixes them is refused.
func allowed(expr string) bool {
	expr = strings.NewReplacer("(", "", ")", "").Replace(expr)
	may := func(id string) bool {
		return slices.ContainsFunc(mayShip, func(l struct {
			spdx  []string
			words string
		}) bool {
			return slices.Contains(l.spdx, strings.TrimSpace(id))
		})
	}
	or, and := strings.Split(expr, " OR "), strings.Split(expr, " AND ")
	if len(or) > 1 {
		return len(and) == 1 && slices.ContainsFunc(or, may)
	}
	return !slices.ContainsFunc(and, func(id string) bool { return !may(id) })
}

const rule = "================================================================================"

// render writes the list of components, then each license text once with the
// components it covers.
func (c *collector) render(name, version string) string {
	comps := make([]component, 0, len(c.components))
	for _, comp := range c.components {
		comps = append(comps, comp)
	}
	slices.SortFunc(comps, func(a, b component) int {
		return strings.Compare(strings.ToLower(a.id()), strings.ToLower(b.id()))
	})
	var b strings.Builder
	fmt.Fprintf(&b, "Third-party notices for %s\n\n", strings.TrimSpace(name+" "+version))
	fmt.Fprintf(&b, "%s includes the open source components listed here. Each is covered by its\nown license, whose full text follows the list.\n\n", name)
	covers := map[string][]string{}
	var order []string
	for _, comp := range comps {
		fmt.Fprintf(&b, "  %s\n", comp.id())
		for _, t := range comp.texts {
			body := strings.TrimSpace(strings.ReplaceAll(t.body, "\r\n", "\n"))
			if body == "" {
				continue
			}
			if covers[body] == nil {
				order = append(order, body)
			}
			covers[body] = append(covers[body], fmt.Sprintf("%s (%s)", comp.id(), t.file))
		}
	}
	for _, body := range order {
		fmt.Fprintf(&b, "\n%s\n%s\n%s\n\n%s\n", rule, strings.Join(covers[body], "\n"), rule, body)
	}
	return b.String()
}

func goOutput(env []string, args ...string) ([]byte, error) {
	cmd := exec.Command("go", args...)
	cmd.Env = append(os.Environ(), env...)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("go %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(stderr.String()))
	}
	return out, nil
}
