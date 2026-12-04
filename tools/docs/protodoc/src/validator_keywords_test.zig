// SPDX-License-Identifier: Apache-2.0
//! validator_test.zig's validator on schemas written in the tests: one accepted and one refused instance of each implemented keyword,
//! with the keyword and the instance path of the failure, the three kinds of reference ($ref to "#", to a pointer, to an anchor, to
//! another document and into a subschema with its own $id), the dynamic-scope rule of $dynamicRef, each unimplemented keyword refused by
//! name, each error (unresolved reference, value of the wrong shape, unsupported pattern, reference loop, duplicate uri), the resolution
//! of references against a base, and the shapes of the mapping table of the schemas protodoc writes.

const std = @import("std");
const V = @import("validator_test.zig");
const Validator = V.Validator;
const Allocator = std.mem.Allocator;
const t = std.testing;
const test_uri = V.test_uri;
const j = V.j;
const build = V.build;
const accept = V.accept;
const refuse = V.refuse;
const resolveUri = V.resolveUri;

test "type: each type name, a list of names, integer and float" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try accept(a, "{'type':'string'}", "'x'");
    try refuse(a, "{'type':'string'}", "1", "type", "");
    try accept(a, "{'type':'null'}", "null");
    try refuse(a, "{'type':'null'}", "0", "type", "");
    try accept(a, "{'type':'boolean'}", "false");
    try refuse(a, "{'type':'boolean'}", "'false'", "type", "");
    try accept(a, "{'type':'object'}", "{}");
    try refuse(a, "{'type':'object'}", "[]", "type", "");
    try accept(a, "{'type':'array'}", "[]");
    try refuse(a, "{'type':'array'}", "{}", "type", "");
    try accept(a, "{'type':'number'}", "1.5");
    try accept(a, "{'type':'number'}", "3");
    try refuse(a, "{'type':'number'}", "'3'", "type", "");
    try accept(a, "{'type':'integer'}", "3");
    try accept(a, "{'type':'integer'}", "3.0");
    try accept(a, "{'type':'integer'}", "123456789012345678901234567890");
    try refuse(a, "{'type':'integer'}", "3.5", "type", "");
    try refuse(a, "{'type':'integer'}", "'3'", "type", "");
    try accept(a, "{'type':['string','null']}", "null");
    try accept(a, "{'type':['string','null']}", "'x'");
    try refuse(a, "{'type':['string','null']}", "1", "type", "");
}

test "enum and const: deep equality with numbers by value and object keys in any order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = "{'enum':[1,'a',null,true,{'k':[1,2]}]}";
    try accept(a, e, "1.0");
    try accept(a, e, "'a'");
    try accept(a, e, "null");
    try accept(a, e, "true");
    try accept(a, e, "{'k':[1.0,2]}");
    try refuse(a, e, "2", "enum", "");
    try refuse(a, e, "false", "enum", "");
    try refuse(a, e, "{'k':[2,1]}", "enum", "");
    try refuse(a, e, "{'k':[1,2],'x':1}", "enum", "");
    try refuse(a, e, "'b'", "enum", "");
    const c = "{'const':{'a':1,'b':[true,null]}}";
    try accept(a, c, "{'b':[true,null],'a':1.0}");
    try refuse(a, c, "{'a':1}", "const", "");
    try refuse(a, c, "{'a':1,'b':[true,false]}", "const", "");
    try refuse(a, c, "{'a':1,'b':[true]}", "const", "");
    try refuse(a, "{'const':'1'}", "1", "const", "");
    try refuse(a, "{'const':1}", "'1'", "const", "");
    try accept(a, "{'const':123456789012345678901234567890}", "123456789012345678901234567890");
    try refuse(a, "{'const':1}", "123456789012345678901234567890", "const", "");
}

test "pattern: a search over strings, other types pass" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try accept(a, "{'pattern':'^a+$'}", "'aaa'");
    try refuse(a, "{'pattern':'^a+$'}", "'ab'", "pattern", "");
    try accept(a, "{'pattern':'b'}", "'abc'");
    try accept(a, "{'pattern':'^a+$'}", "5");
    try accept(a, "{'pattern':'^-?[0-9]{1,19}$'}", "'-12'");
    try refuse(a, "{'pattern':'^-?[0-9]{1,19}$'}", "'12345678901234567890'", "pattern", "");
    try accept(a, "{'pattern':'^a\\\\.b$'}", "'a.b'");
    try refuse(a, "{'pattern':'^a\\\\.b$'}", "'axb'", "pattern", "");
}

test "minimum, maximum, exclusiveMinimum and exclusiveMaximum at and beyond their bounds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const i32s = "{'type':'integer','minimum':-2147483648,'maximum':2147483647}";
    try accept(a, i32s, "-2147483648");
    try accept(a, i32s, "2147483647");
    try accept(a, i32s, "5.0");
    try refuse(a, i32s, "2147483648", "maximum", "");
    try refuse(a, i32s, "-2147483649", "minimum", "");
    try refuse(a, i32s, "123456789012345678901234567890", "maximum", "");
    try refuse(a, i32s, "1.5", "type", "");
    const ex = "{'exclusiveMinimum':0,'exclusiveMaximum':10}";
    try accept(a, ex, "5");
    try accept(a, ex, "0.5");
    try refuse(a, ex, "0", "exclusiveMinimum", "");
    try refuse(a, ex, "10", "exclusiveMaximum", "");
    try accept(a, ex, "'x'");
    try accept(a, "{'minimum':1.5}", "1.5");
    try refuse(a, "{'minimum':1.5}", "1", "minimum", "");
}

test "minLength and maxLength count code points" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = "{'minLength':2,'maxLength':3}";
    try accept(a, s, "'ab'");
    try accept(a, s, "'\u{e9}\u{e9}'");
    try accept(a, s, "'\u{1f600}\u{1f600}\u{1f600}'");
    try refuse(a, s, "'\u{e9}'", "minLength", "");
    try refuse(a, s, "'abcd'", "maxLength", "");
    try refuse(a, s, "'\u{e9}\u{e9}\u{e9}\u{e9}'", "maxLength", "");
    try accept(a, s, "1");
    try accept(a, "{'minLength':2.0}", "'ab'");
}

test "minItems, maxItems and uniqueItems" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = "{'minItems':1,'maxItems':2}";
    try accept(a, s, "[1]");
    try accept(a, s, "[1,2]");
    try refuse(a, s, "[]", "minItems", "");
    try refuse(a, s, "[1,2,3]", "maxItems", "");
    try accept(a, s, "'abc'");
    const u = "{'uniqueItems':true}";
    try accept(a, u, "[]");
    try accept(a, u, "[1,2,'1']");
    try accept(a, u, "[{'a':1},{'a':2}]");
    try refuse(a, u, "[1,2,1]", "uniqueItems", "");
    try refuse(a, u, "[1,1.0]", "uniqueItems", "");
    try refuse(a, u, "[{'a':1,'b':2},{'b':2,'a':1}]", "uniqueItems", "");
    try refuse(a, u, "[[1,2],[1,2]]", "uniqueItems", "");
    try accept(a, "{'uniqueItems':false}", "[1,1]");
    try accept(a, u, "{'a':1}");
}

test "required, properties and additionalProperties" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try accept(a, "{'required':['a','b']}", "{'a':1,'b':2,'c':3}");
    try refuse(a, "{'required':['a','b']}", "{'a':1}", "required", "");
    try accept(a, "{'required':['a']}", "[]");
    const p = "{'properties':{'a':{'type':'string'},'b':{'type':'integer'}}}";
    try accept(a, p, "{'a':'x','b':1,'other':[]}");
    try accept(a, p, "{}");
    try accept(a, p, "'text'");
    try refuse(a, p, "{'a':1}", "type", "/a");
    try refuse(a, p, "{'a':'x','b':'y'}", "type", "/b");
    const closed = "{'properties':{'a':true},'additionalProperties':false}";
    try accept(a, closed, "{'a':1}");
    try refuse(a, closed, "{'a':1,'zzz':1}", "false schema", "/zzz");
    const typed = "{'properties':{'a':{'type':'string'}},'additionalProperties':{'type':'integer'}}";
    try accept(a, typed, "{'a':'x','n':1}");
    try refuse(a, typed, "{'a':'x','n':'1'}", "type", "/n");
    try refuse(a, typed, "{'a':1}", "type", "/a");
    try accept(a, "{'additionalProperties':false}", "{}");
    try refuse(a, "{'additionalProperties':false}", "{'x':1}", "false schema", "/x");
    try accept(a, "{'additionalProperties':false}", "[1]");
    try refuse(a, "{'properties':{'a/b':{'type':'string'},'c~d':{'type':'string'}}}", "{'a/b':1}", "type", "/a~1b");
    try refuse(a, "{'properties':{'c~d':{'type':'string'}}}", "{'c~d':1}", "type", "/c~0d");
}

test "propertyNames and items" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = "{'propertyNames':{'pattern':'^-?[0-9]{1,10}$'}}";
    try accept(a, n, "{'1':'x','-20':'y'}");
    try accept(a, n, "{}");
    try refuse(a, n, "{'1':'x','k':'y'}", "pattern", "");
    try accept(a, n, "[]");
    const i = "{'items':{'type':'integer'}}";
    try accept(a, i, "[1,2,3]");
    try accept(a, i, "[]");
    try refuse(a, i, "[1,'x']", "type", "/1");
    try accept(a, i, "'x'");
    try refuse(a, "{'properties':{'l':{'items':{'items':{'type':'string'}}}}}", "{'l':[['a'],['b',2]]}", "type", "/l/1/1");
}

test "allOf, anyOf, oneOf and not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const all = "{'allOf':[{'type':'integer'},{'minimum':5}]}";
    try accept(a, all, "5");
    try refuse(a, all, "4", "minimum", "");
    try refuse(a, all, "'x'", "type", "");
    const any = "{'anyOf':[{'type':'number'},{'enum':['NaN','Infinity','-Infinity']}]}";
    try accept(a, any, "1.5");
    try accept(a, any, "'NaN'");
    try accept(a, any, "'-Infinity'");
    try refuse(a, any, "'nan'", "anyOf", "");
    try refuse(a, any, "null", "anyOf", "");
    const one = "{'oneOf':[{'type':'integer'},{'minimum':0}]}";
    try accept(a, one, "-5");
    try accept(a, one, "1.5");
    try refuse(a, one, "5", "oneOf", "");
    try refuse(a, one, "-1.5", "oneOf", "");
    const not = "{'not':{'anyOf':[{'required':['a','b']},{'required':['c','d']}]}}";
    try accept(a, not, "{'a':1,'c':1}");
    try accept(a, not, "{}");
    try refuse(a, not, "{'a':1,'b':1}", "not", "");
    try refuse(a, not, "{'c':1,'d':1,'a':0}", "not", "");
}

test "boolean schemas" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try accept(a, "true", "{'a':[1]}");
    try refuse(a, "false", "1", "false schema", "");
    try accept(a, "{'properties':{'a':true}}", "{'a':1}");
    try refuse(a, "{'properties':{'a':false}}", "{'a':1}", "false schema", "/a");
    try accept(a, "{'properties':{'a':false}}", "{'b':1}");
    try accept(a, "{'allOf':[true,true]}", "1");
    try refuse(a, "{'allOf':[true,false]}", "1", "false schema", "");
}

test "annotation keywords change nothing, format included" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = "{'$schema':'https://json-schema.org/draft/2020-12/schema','$comment':'c','title':'t','description':'d','default':1," ++
        "'deprecated':true,'readOnly':true,'writeOnly':true,'examples':[1],'format':'date-time'," ++
        "'contentEncoding':'base64','contentMediaType':'text/plain','$vocabulary':{'https://x.test/v':true}}";
    try accept(a, s, "'not a date'");
    try accept(a, s, "5");
}

test "$ref: to the document itself recurses" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = "{'type':'object','properties':{'c':{'$ref':'#'}},'additionalProperties':false}";
    try accept(a, s, "{'c':{'c':{'c':{}}}}");
    try refuse(a, s, "{'c':{'c':1}}", "type", "/c/c");
    try refuse(a, s, "{'c':{'zz':1}}", "false schema", "/c/zz");
}

test "$ref: to a $defs entry whose name holds a dot, a slash and a tilde" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dot = "{'$defs':{'a.b':{'type':'integer'}},'properties':{'x':{'$ref':'#/$defs/a.b'}}}";
    try accept(a, dot, "{'x':1}");
    try refuse(a, dot, "{'x':'1'}", "type", "/x");
    const slash = "{'$defs':{'a/b':{'type':'integer'},'m~n':{'type':'string'}},'properties':{'x':{'$ref':'#/$defs/a~1b'},'y':{'$ref':'#/$defs/m~0n'}}}";
    try accept(a, slash, "{'x':1,'y':'s'}");
    try refuse(a, slash, "{'x':'s'}", "type", "/x");
    try refuse(a, slash, "{'y':1}", "type", "/y");
    const arr = "{'allOf':[{'type':'string'}],'$ref':'#/allOf/0'}";
    try accept(a, arr, "'x'");
    try refuse(a, arr, "1", "type", "");
}

test "$ref: to an anchor, to another document, and into a subschema that has its own $id" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const anchor = "{'$defs':{'z':{'$anchor':'zed','type':'string'}},'$ref':'#zed'}";
    try accept(a, anchor, "'x'");
    try refuse(a, anchor, "1", "type", "");

    var v = Validator.init(a);
    try v.addDocument("https://t.test/other", try j(a, "{'$defs':{'n':{'type':'integer'}},'type':'object'}"));
    try v.addDocument(test_uri, try j(a, "{'properties':{'x':{'$ref':'other#/$defs/n'},'y':{'$ref':'https://t.test/other'}," ++
        "'z':{'$ref':'/other#/$defs/n'}}}"));
    try t.expect((try v.validate(test_uri, try j(a, "{'x':1,'y':{},'z':2}"))) == null);
    const f1 = (try v.validate(test_uri, try j(a, "{'x':'s'}"))).?;
    try t.expectEqualStrings("type", f1.keyword);
    try t.expectEqualStrings("/x", f1.instance_path);
    const f2 = (try v.validate(test_uri, try j(a, "{'y':[]}"))).?;
    try t.expectEqualStrings("/y", f2.instance_path);
    const f3 = (try v.validate(test_uri, try j(a, "{'z':'s'}"))).?;
    try t.expectEqualStrings("/z", f3.instance_path);
    try t.expect((try v.validate("https://t.test/other#/$defs/n", try j(a, "3"))) == null);
    try t.expect((try v.validate("https://t.test/other#/$defs/n", try j(a, "'x'"))) != null);

    const sub = try build(a, "{'$defs':{'sub':{'$id':'https://t.test/sub','$defs':{'i':{'type':'integer'}}," ++
        "'properties':{'v':{'$ref':'#/$defs/i'}}}},'$ref':'sub'}");
    var vs = sub;
    try t.expect((try vs.validate(test_uri, try j(a, "{'v':1}"))) == null);
    const f4 = (try vs.validate(test_uri, try j(a, "{'v':'x'}"))).?;
    try t.expectEqualStrings("/v", f4.instance_path);

    var rel = try build(a, "{'$id':'https://t.test/dir/root','$ref':'child','$defs':{'c':{'$id':'child','type':'boolean'}}}");
    try t.expect((try rel.validate(test_uri, try j(a, "true"))) == null);
    try t.expect((try rel.validate(test_uri, try j(a, "1"))) != null);
}

test "$dynamicRef: the outermost resource with the dynamic anchor is taken" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = Validator.init(a);
    try v.addDocument("https://t.test/a", try j(a, "{'$id':'https://t.test/a','$dynamicAnchor':'node','type':'object'," ++
        "'properties':{'child':{'$dynamicRef':'#node'}}}"));
    try v.addDocument("https://t.test/b", try j(a, "{'$id':'https://t.test/b','$dynamicAnchor':'node','$ref':'a'," ++
        "'properties':{'extra':{'type':'string'}}}"));
    // Against a alone the child is checked by a, which knows nothing of "extra".
    try t.expect((try v.validate("https://t.test/a", try j(a, "{'child':{'extra':1}}"))) == null);
    // Against b the child is checked by b, the outermost with the anchor.
    const f = (try v.validate("https://t.test/b", try j(a, "{'extra':'s','child':{'extra':1}}"))).?;
    try t.expectEqualStrings("type", f.keyword);
    try t.expectEqualStrings("/child/extra", f.instance_path);
    try t.expect((try v.validate("https://t.test/b", try j(a, "{'extra':'s','child':{'extra':'t','child':{}}}"))) == null);
    try t.expect((try v.validate("https://t.test/b", try j(a, "{'child':[]}"))) != null);
}

test "$dynamicRef: to a plain anchor or a pointer is an ordinary reference" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = "{'$defs':{'x':{'$anchor':'p','type':'integer'}},'$dynamicRef':'#p'}";
    try accept(a, s, "1");
    try refuse(a, s, "'a'", "type", "");
    const p = "{'$defs':{'x':{'type':'integer'}},'$dynamicRef':'#/$defs/x'}";
    try accept(a, p, "1");
    try refuse(a, p, "'a'", "type", "");
    const alone = "{'$dynamicAnchor':'me','type':'array','items':{'$dynamicRef':'#me'}}";
    try accept(a, alone, "[[],[[]]]");
    try refuse(a, alone, "[[],[1]]", "type", "/1/0");
}

test "each keyword the validator does not implement is refused and named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const unsupported = [_][]const u8{
        "minProperties", "maxProperties", "multipleOf",     "prefixItems", "contains",        "patternProperties", "dependentSchemas",
        "dependentRequired", "if",         "then",           "else",        "unevaluatedItems", "unevaluatedProperties", "$recursiveRef",
        "minContains", "maxContains", "contentSchema", "madeUpKeyword",
    };
    for (unsupported) |kw| {
        const text = try std.fmt.allocPrint(a, "{{'type':'object','{s}':1}}", .{kw});
        var v = try build(a, text);
        try t.expectError(error.UnsupportedKeyword, v.validate(test_uri, try j(a, "{}")));
        try t.expectEqualStrings(kw, v.diagnostic);
    }
    // Also in a nested schema the instance reaches, and in a subschema reached by $ref.
    var n = try build(a, "{'properties':{'a':{'if':true}}}");
    try t.expectError(error.UnsupportedKeyword, n.validate(test_uri, try j(a, "{'a':1}")));
    try t.expectEqualStrings("if", n.diagnostic);
    var r = try build(a, "{'$defs':{'d':{'multipleOf':2}},'$ref':'#/$defs/d'}");
    try t.expectError(error.UnsupportedKeyword, r.validate(test_uri, try j(a, "4")));
    try t.expectEqualStrings("multipleOf", r.diagnostic);
    // A failing keyword before it does not hide it.
    var f = try build(a, "{'type':'string','minProperties':1}");
    try t.expectError(error.UnsupportedKeyword, f.validate(test_uri, try j(a, "1")));
}

test "an unresolvable reference is an error, never a pass" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = [_][]const u8{
        "missing",
        "#/$defs/none",
        "#nope",
        "#/type/0",
        "#/allOf/9",
        "#/allOf/x",
        "https://elsewhere.test/x",
    };
    for (bad) |ref| {
        const text = try std.fmt.allocPrint(a, "{{'type':'string','allOf':[true],'$ref':'{s}'}}", .{ref});
        var v = try build(a, text);
        try t.expectError(error.UnresolvedRef, v.validate(test_uri, try j(a, "'x'")));
        try t.expectEqualStrings(ref, v.diagnostic);
    }
    var d = try build(a, "{'$dynamicRef':'#nothing'}");
    try t.expectError(error.UnresolvedRef, d.validate(test_uri, try j(a, "1")));
    var u = try build(a, "true");
    try t.expectError(error.UnresolvedRef, u.validate("https://t.test/unknown", try j(a, "1")));
}

test "a schema with a value of the wrong shape is an error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = [_][]const u8{
        "{'type':5}",
        "{'type':[5]}",
        "{'type':'nope'}",
        "{'type':['nope']}",
        "{'enum':5}",
        "{'required':5}",
        "{'required':[1]}",
        "{'properties':5}",
        "{'allOf':[]}",
        "{'anyOf':5}",
        "{'oneOf':[]}",
        "{'minLength':-1}",
        "{'maxLength':'x'}",
        "{'minItems':1.5}",
        "{'maxItems':true}",
        "{'minimum':'x'}",
        "{'exclusiveMaximum':null}",
        "{'uniqueItems':1}",
        "{'pattern':5}",
        "{'$ref':5}",
        "{'$dynamicRef':5}",
        "{'properties':{'a':5}}",
        "{'properties':{'a':{'items':'x'}}}",
        "{'properties':{'a':{'$id':5}}}",
        "5",
    };
    for (bad) |s| {
        var v = try build(a, s);
        try t.expectError(error.InvalidSchema, v.validate(test_uri, try j(a, "{'a':[1]}")));
    }
    var w = try build(a, "{'type':5}");
    _ = w.validate(test_uri, try j(a, "1")) catch {};
    try t.expectEqualStrings("type", w.diagnostic);
}

test "a pattern outside the supported part is an error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = try build(a, "{'pattern':'\\\\d+'}");
    try t.expectError(error.UnsupportedPattern, v.validate(test_uri, try j(a, "'12'")));
    try t.expectEqualStrings("\\d+", v.diagnostic);
}

test "a reference loop ends with an error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = try build(a, "{'$ref':'#'}");
    try t.expectError(error.TooDeep, v.validate(test_uri, try j(a, "1")));
}

test "a uri registered twice is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = try build(a, "{}");
    try t.expectError(error.DuplicateResource, v.addDocument(test_uri, try j(a, "{}")));
    try t.expectError(error.DuplicateResource, v.addDocument("https://t.test/other", try j(a, "{'$id':'https://t.test/s'}")));
    var w = try build(a, "{'$id':'https://t.test/id'}");
    try t.expectError(error.DuplicateResource, w.addDocument(test_uri, try j(a, "{}")));
    try t.expectError(error.DuplicateResource, w.addDocument("https://t.test/third", try j(a, "{'$id':'https://t.test/id'}")));
    try t.expectError(error.DuplicateResource, build(a, "{'$defs':{'a':{'$id':'https://t.test/dup'},'b':{'$id':'https://t.test/dup'}}}"));
}

test "a document with an $id is served under it and under the uri it was added with" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = Validator.init(a);
    try v.addDocument("file:///x/schema.json", try j(a, "{'$id':'https://t.test/named','type':'integer'}"));
    try t.expect((try v.validate("https://t.test/named", try j(a, "1"))) == null);
    try t.expect((try v.validate("file:///x/schema.json", try j(a, "1"))) == null);
    try t.expect((try v.validate("https://t.test/named", try j(a, "'x'"))) != null);
}

test "references resolve against a base uri" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][3][]const u8{
        .{ "https://a.test/x/y.json", "z.json", "https://a.test/x/z.json" },
        .{ "https://a.test/x/y.json", "#/a", "https://a.test/x/y.json#/a" },
        .{ "https://a.test/x/y.json#old", "#new", "https://a.test/x/y.json#new" },
        .{ "https://a.test/x/y.json", "", "https://a.test/x/y.json" },
        .{ "https://a.test/x/y.json", "/q", "https://a.test/q" },
        .{ "https://a.test/x/y.json", "https://b.test/w#n", "https://b.test/w#n" },
        .{ "https://a.test/x/y.json#f", "other#n", "https://a.test/x/other#n" },
        .{ "https://a.test/x/y.json", "sub/z", "https://a.test/x/sub/z" },
        .{ "urn:ex:a", "urn:ex:b#c", "urn:ex:b#c" },
        .{ "x", "y", "y" },
        .{ "x", "/y", "/y" },
        .{ "https://json-schema.org/draft/2020-12/schema", "meta/core", "https://json-schema.org/draft/2020-12/meta/core" },
    };
    for (cases) |c| {
        const got = try resolveUri(a, c[0], c[1]);
        try t.expectEqualStrings(c[2], got);
    }
}

test "the schemas protodoc writes: each shape of the mapping table is checked" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = "{'type':'object','properties':{'a':{'type':'string'},'b':{'type':'string'}," ++
        "'fDouble':{'anyOf':[{'type':'number'},{'enum':['NaN','Infinity','-Infinity']}]}," ++
        "'fInt64':{'type':'string','pattern':'^-?[0-9]{1,19}$'}," ++
        "'fMap':{'type':'object','propertyNames':{'pattern':'^-?[0-9]{1,10}$'},'additionalProperties':{'type':'string'}}," ++
        "'fList':{'type':'array','items':{'$ref':'#/$defs/Leaf'}},'fSelf':{'$ref':'#'}}," ++
        "'not':{'anyOf':[{'required':['a','b']}]},'additionalProperties':false," ++
        "'$defs':{'Leaf':{'type':'object','properties':{'note':{'type':'string'}},'additionalProperties':false}}}";
    try accept(a, s, "{'fDouble':'NaN','fInt64':'-5','fMap':{'1':'x'},'fList':[{'note':'n'}],'fSelf':{'a':'x'}}");
    try refuse(a, s, "{'fDouble':'nan'}", "anyOf", "/fDouble");
    try refuse(a, s, "{'fInt64':5}", "type", "/fInt64");
    try refuse(a, s, "{'fMap':{'x':'y'}}", "pattern", "/fMap");
    try refuse(a, s, "{'fMap':{'1':2}}", "type", "/fMap/1");
    try refuse(a, s, "{'fList':[{'note':'n'},{'bad':1}]}", "false schema", "/fList/1/bad");
    try refuse(a, s, "{'a':'1','b':'2'}", "not", "");
    try refuse(a, s, "{'zzz':1}", "false schema", "/zzz");
    try refuse(a, s, "{'fSelf':{'zzz':1}}", "false schema", "/fSelf/zzz");
}
