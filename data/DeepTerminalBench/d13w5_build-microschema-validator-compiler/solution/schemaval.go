package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"regexp"
	"strconv"
	"strings"
	"unicode"
)

// ── Schema AST ──

type Field struct {
	Name        string            `json:"name"`
	Type        string            `json:"type"`
	Required    bool              `json:"required"`
	Constraints map[string]interface{} `json:"constraints"`
}

type TypeDef struct {
	Name   string  `json:"name"`
	Fields []Field `json:"fields"`
}

// ── Parser ──

type Parser struct {
	input string
	pos   int
}

func NewParser(input string) *Parser {
	return &Parser{input: input, pos: 0}
}

func (p *Parser) skipWS() {
	for p.pos < len(p.input) {
		if p.input[p.pos] == '/' && p.pos+1 < len(p.input) && p.input[p.pos+1] == '/' {
			for p.pos < len(p.input) && p.input[p.pos] != '\n' {
				p.pos++
			}
			continue
		}
		if unicode.IsSpace(rune(p.input[p.pos])) {
			p.pos++
			continue
		}
		break
	}
}

func (p *Parser) expect(s string) error {
	p.skipWS()
	if p.pos+len(s) > len(p.input) || p.input[p.pos:p.pos+len(s)] != s {
		return fmt.Errorf("expected '%s' at position %d", s, p.pos)
	}
	p.pos += len(s)
	return nil
}

func (p *Parser) peek() byte {
	p.skipWS()
	if p.pos >= len(p.input) {
		return 0
	}
	return p.input[p.pos]
}

func (p *Parser) readIdent() string {
	p.skipWS()
	start := p.pos
	for p.pos < len(p.input) && (unicode.IsLetter(rune(p.input[p.pos])) || unicode.IsDigit(rune(p.input[p.pos])) || p.input[p.pos] == '_') {
		p.pos++
	}
	return p.input[start:p.pos]
}

func (p *Parser) readQuoted() (string, error) {
	p.skipWS()
	if p.pos >= len(p.input) || p.input[p.pos] != '"' {
		return "", fmt.Errorf("expected '\"' at position %d", p.pos)
	}
	p.pos++
	start := p.pos
	for p.pos < len(p.input) && p.input[p.pos] != '"' {
		p.pos++
	}
	if p.pos >= len(p.input) {
		return "", fmt.Errorf("unterminated string")
	}
	s := p.input[start:p.pos]
	p.pos++
	return s, nil
}

func (p *Parser) readNumber() (interface{}, error) {
	p.skipWS()
	start := p.pos
	if p.pos < len(p.input) && p.input[p.pos] == '-' {
		p.pos++
	}
	for p.pos < len(p.input) && unicode.IsDigit(rune(p.input[p.pos])) {
		p.pos++
	}
	isFloat := false
	if p.pos < len(p.input) && p.input[p.pos] == '.' {
		isFloat = true
		p.pos++
		for p.pos < len(p.input) && unicode.IsDigit(rune(p.input[p.pos])) {
			p.pos++
		}
	}
	s := p.input[start:p.pos]
	if isFloat {
		v, err := strconv.ParseFloat(s, 64)
		return v, err
	}
	v, err := strconv.Atoi(s)
	return v, err
}

func (p *Parser) parseConstraints() (map[string]interface{}, error) {
	constraints := make(map[string]interface{})
	if err := p.expect("["); err != nil {
		return constraints, nil
	}
	for {
		name := p.readIdent()
		if name == "" {
			return nil, fmt.Errorf("expected constraint name")
		}
		if err := p.expect("="); err != nil {
			return nil, err
		}
		p.skipWS()
		var val interface{}
		if p.pos < len(p.input) && p.input[p.pos] == '"' {
			s, err := p.readQuoted()
			if err != nil {
				return nil, err
			}
			val = s
		} else {
			n, err := p.readNumber()
			if err != nil {
				return nil, err
			}
			val = n
		}
		constraints[name] = val
		p.skipWS()
		if p.pos < len(p.input) && p.input[p.pos] == ',' {
			p.pos++
			continue
		}
		break
	}
	if err := p.expect("]"); err != nil {
		return nil, err
	}
	return constraints, nil
}

func (p *Parser) parseField() (*Field, error) {
	name := p.readIdent()
	if name == "" {
		return nil, fmt.Errorf("expected field name")
	}
	if err := p.expect(":"); err != nil {
		return nil, err
	}
	typeName := p.readIdent()
	if typeName == "" {
		return nil, fmt.Errorf("expected type name")
	}
	field := &Field{
		Name:        name,
		Type:        typeName,
		Required:    false,
		Constraints: make(map[string]interface{}),
	}
	p.skipWS()
	if p.peek() == '[' {
		constraints, err := p.parseConstraints()
		if err != nil {
			return nil, err
		}
		field.Constraints = constraints
	}
	p.skipWS()
	// Check for 'required'
	saved := p.pos
	ident := p.readIdent()
	if ident == "required" {
		field.Required = true
	} else {
		p.pos = saved
	}
	// optional semicolon
	p.skipWS()
	if p.pos < len(p.input) && p.input[p.pos] == ';' {
		p.pos++
	}
	return field, nil
}

func (p *Parser) parseTypeDef() (*TypeDef, error) {
	if err := p.expect("type"); err != nil {
		return nil, err
	}
	name := p.readIdent()
	if name == "" {
		return nil, fmt.Errorf("expected type name")
	}
	if err := p.expect("{"); err != nil {
		return nil, err
	}
	td := &TypeDef{Name: name}
	for {
		p.skipWS()
		if p.pos >= len(p.input) {
			return nil, fmt.Errorf("unexpected end of input, expected '}'")
		}
		if p.input[p.pos] == '}' {
			p.pos++
			break
		}
		field, err := p.parseField()
		if err != nil {
			return nil, err
		}
		td.Fields = append(td.Fields, *field)
	}
	return td, nil
}

func (p *Parser) parseSchema() ([]*TypeDef, error) {
	var types []*TypeDef
	for {
		p.skipWS()
		if p.pos >= len(p.input) {
			break
		}
		td, err := p.parseTypeDef()
		if err != nil {
			return nil, err
		}
		types = append(types, td)
	}
	return types, nil
}

// ── Type Resolution & Cycle Detection ──

func resolveTypes(types []*TypeDef) error {
	typeMap := make(map[string]*TypeDef)
	primitives := map[string]bool{"string": true, "int": true, "float": true, "bool": true}
	for _, t := range types {
		typeMap[t.Name] = t
	}
	for _, t := range types {
		for _, f := range t.Fields {
			if !primitives[f.Type] {
				if _, ok := typeMap[f.Type]; !ok {
					return fmt.Errorf("undefined type '%s' referenced in field '%s' of type '%s'", f.Type, f.Name, t.Name)
				}
			}
		}
	}
	// Cycle detection via DFS
	visited := make(map[string]int) // 0=unvisited, 1=visiting, 2=done
	var dfs func(name string) error
	dfs = func(name string) error {
		if visited[name] == 1 {
			return fmt.Errorf("circular type reference detected involving '%s'", name)
		}
		if visited[name] == 2 {
			return nil
		}
		visited[name] = 1
		t := typeMap[name]
		if t != nil {
			for _, f := range t.Fields {
				if !primitives[f.Type] {
					if err := dfs(f.Type); err != nil {
						return err
					}
				}
			}
		}
		visited[name] = 2
		return nil
	}
	for _, t := range types {
		if err := dfs(t.Name); err != nil {
			return err
		}
	}
	return nil
}

// ── Validation ──

type ValidationError struct {
	Path    string `json:"path"`
	Message string `json:"message"`
	Rule    string `json:"rule"`
}

type ValidationReport struct {
	Valid          bool              `json:"valid"`
	Errors        []ValidationError `json:"errors"`
	RecordsChecked int              `json:"records_checked"`
	RecordsValid   int              `json:"records_valid"`
	RecordsInvalid int              `json:"records_invalid"`
}

func validateValue(value interface{}, field Field, path string, typeMap map[string]*TypeDef, errors *[]ValidationError) {
	primitives := map[string]bool{"string": true, "int": true, "float": true, "bool": true}
	if primitives[field.Type] {
		validatePrimitive(value, field, path, errors)
	} else {
		// Custom type reference
		obj, ok := value.(map[string]interface{})
		if !ok {
			*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("expected object for type '%s', got %T", field.Type, value), Rule: "type"})
			return
		}
		refType := typeMap[field.Type]
		if refType != nil {
			validateObject(obj, refType, path, typeMap, errors)
		}
	}
}

func validatePrimitive(value interface{}, field Field, path string, errors *[]ValidationError) {
	switch field.Type {
	case "string":
		s, ok := value.(string)
		if !ok {
			*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("expected string, got %T", value), Rule: "type"})
			return
		}
		if v, ok := field.Constraints["minlen"]; ok {
			minlen := toInt(v)
			if len(s) < minlen {
				*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("string length %d is less than minimum %d", len(s), minlen), Rule: "minlen"})
			}
		}
		if v, ok := field.Constraints["maxlen"]; ok {
			maxlen := toInt(v)
			if len(s) > maxlen {
				*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("string length %d exceeds maximum %d", len(s), maxlen), Rule: "maxlen"})
			}
		}
		if v, ok := field.Constraints["pattern"]; ok {
			pattern := fmt.Sprintf("%v", v)
			matched, err := regexp.MatchString(pattern, s)
			if err != nil || !matched {
				*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("string '%s' does not match pattern '%s'", s, pattern), Rule: "pattern"})
			}
		}
	case "int":
		num, ok := value.(float64)
		if !ok {
			*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("expected int, got %T", value), Rule: "type"})
			return
		}
		if num != math.Trunc(num) {
			*errors = append(*errors, ValidationError{Path: path, Message: "expected int, got float", Rule: "type"})
			return
		}
		intVal := int(num)
		if v, ok := field.Constraints["min"]; ok {
			minVal := toInt(v)
			if intVal < minVal {
				*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("value %d is less than minimum %d", intVal, minVal), Rule: "min"})
			}
		}
		if v, ok := field.Constraints["max"]; ok {
			maxVal := toInt(v)
			if intVal > maxVal {
				*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("value %d exceeds maximum %d", intVal, maxVal), Rule: "max"})
			}
		}
	case "float":
		num, ok := value.(float64)
		if !ok {
			*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("expected float, got %T", value), Rule: "type"})
			return
		}
		if v, ok := field.Constraints["min"]; ok {
			minVal := toFloat(v)
			if num < minVal {
				*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("value %f is less than minimum %f", num, minVal), Rule: "min"})
			}
		}
		if v, ok := field.Constraints["max"]; ok {
			maxVal := toFloat(v)
			if num > maxVal {
				*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("value %f exceeds maximum %f", num, maxVal), Rule: "max"})
			}
		}
	case "bool":
		_, ok := value.(bool)
		if !ok {
			*errors = append(*errors, ValidationError{Path: path, Message: fmt.Sprintf("expected bool, got %T", value), Rule: "type"})
		}
	}
}

func validateObject(obj map[string]interface{}, typeDef *TypeDef, basePath string, typeMap map[string]*TypeDef, errors *[]ValidationError) {
	for _, field := range typeDef.Fields {
		fieldPath := basePath + "." + field.Name
		value, exists := obj[field.Name]
		if !exists {
			if field.Required {
				*errors = append(*errors, ValidationError{Path: fieldPath, Message: "field is required", Rule: "required"})
			}
			continue
		}
		validateValue(value, field, fieldPath, typeMap, errors)
	}
}

func toInt(v interface{}) int {
	switch n := v.(type) {
	case int:
		return n
	case float64:
		return int(n)
	case string:
		i, _ := strconv.Atoi(n)
		return i
	}
	return 0
}

func toFloat(v interface{}) float64 {
	switch n := v.(type) {
	case float64:
		return n
	case int:
		return float64(n)
	case string:
		f, _ := strconv.ParseFloat(n, 64)
		return f
	}
	return 0
}

// ── Main ──

func compileSchema(schemaFile string) ([]*TypeDef, error) {
	data, err := os.ReadFile(schemaFile)
	if err != nil {
		return nil, fmt.Errorf("cannot read schema file: %v", err)
	}
	parser := NewParser(string(data))
	types, err := parser.parseSchema()
	if err != nil {
		return nil, fmt.Errorf("schema parse error: %v", err)
	}
	if len(types) == 0 {
		return nil, fmt.Errorf("no type definitions found")
	}
	if err := resolveTypes(types); err != nil {
		return nil, err
	}
	return types, nil
}

func doCompile(schemaFile, outputFile string) error {
	types, err := compileSchema(schemaFile)
	if err != nil {
		return err
	}
	// Output the last (main) type as compiled schema
	mainType := types[len(types)-1]
	data, err := json.MarshalIndent(mainType, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(outputFile, data, 0644)
}

func doValidate(compiledFile, dataFile, outputFile string) error {
	// Load compiled schema
	schemaData, err := os.ReadFile(compiledFile)
	if err != nil {
		return err
	}
	var mainType TypeDef
	if err := json.Unmarshal(schemaData, &mainType); err != nil {
		return err
	}
	return runValidation(&mainType, nil, dataFile, outputFile)
}

func doCheck(schemaFile, dataFile, outputFile string) error {
	types, err := compileSchema(schemaFile)
	if err != nil {
		return err
	}
	mainType := types[len(types)-1]
	typeMap := make(map[string]*TypeDef)
	for _, t := range types {
		typeMap[t.Name] = t
	}
	return runValidation(mainType, typeMap, dataFile, outputFile)
}

func runValidation(mainType *TypeDef, typeMap map[string]*TypeDef, dataFile, outputFile string) error {
	if typeMap == nil {
		typeMap = make(map[string]*TypeDef)
		typeMap[mainType.Name] = mainType
	}

	dataBytes, err := os.ReadFile(dataFile)
	if err != nil {
		return err
	}

	var rawData interface{}
	if err := json.Unmarshal(dataBytes, &rawData); err != nil {
		return err
	}

	report := ValidationReport{Errors: []ValidationError{}}

	// Handle array or single object
	var records []map[string]interface{}
	switch v := rawData.(type) {
	case []interface{}:
		for _, item := range v {
			if obj, ok := item.(map[string]interface{}); ok {
				records = append(records, obj)
			}
		}
	case map[string]interface{}:
		records = append(records, v)
	}

	report.RecordsChecked = len(records)
	for i, record := range records {
		var recErrors []ValidationError
		var basePath string
		if len(records) > 1 {
			basePath = fmt.Sprintf("$[%d]", i)
		} else {
			basePath = "$"
		}
		validateObject(record, mainType, basePath, typeMap, &recErrors)
		if len(recErrors) > 0 {
			report.RecordsInvalid++
			report.Errors = append(report.Errors, recErrors...)
		} else {
			report.RecordsValid++
		}
	}
	report.Valid = report.RecordsInvalid == 0

	data, err := json.MarshalIndent(report, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(outputFile, data, 0644)
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: schemaval <compile|validate|check> ...\n")
		os.Exit(1)
	}

	cmd := os.Args[1]
	switch cmd {
	case "compile":
		if len(os.Args) < 5 || os.Args[3] != "-o" {
			fmt.Fprintf(os.Stderr, "usage: schemaval compile <schema.mschema> -o <output.json>\n")
			os.Exit(1)
		}
		if err := doCompile(os.Args[2], os.Args[4]); err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
	case "validate":
		if len(os.Args) < 6 || os.Args[4] != "-o" {
			fmt.Fprintf(os.Stderr, "usage: schemaval validate <compiled.json> <data.json> -o <output.json>\n")
			os.Exit(1)
		}
		if err := doValidate(os.Args[2], os.Args[3], os.Args[5]); err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
	case "check":
		if len(os.Args) < 6 || os.Args[4] != "-o" {
			fmt.Fprintf(os.Stderr, "usage: schemaval check <schema.mschema> <data.json> -o <output.json>\n")
			os.Exit(1)
		}
		if err := doCheck(os.Args[2], os.Args[3], os.Args[5]); err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", cmd)
		os.Exit(1)
	}

	_ = strings.Contains // suppress unused import warning
}
