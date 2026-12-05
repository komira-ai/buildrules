//! One hand-written block for each language and its spans, marked by hand as marks_test.zig reads them. Each language's test
//! (`hl_<lang>_sample`) compares its tokenizer with these; highlight_test.zig runs every block under every language.

pub const Sample = struct { src: []const u8, want: []const u8 };

pub const sh = Sample{
    .src =
    \\#!/bin/sh
    \\# Build the site.
    \\set -eu
    \\for f in docs/*.md; do
    \\  if [ -f "$f" ]; then
    \\    echo "page: ${f%.md}" 'raw $x' > out.txt 2>&1
    \\  fi
    \\done
    \\export PATH=$HOME/bin:$PATH
    \\exit $?
    ,
    .want =
    \\«comment:#!/bin/sh»
    \\«comment:# Build the site.»
    \\set -eu
    \\«keyword:for» f «keyword:in» docs/*.md; «keyword:do»
    \\  «keyword:if» [ -f «string:"$f"» ]; «keyword:then»
    \\    echo «string:"page: ${f%.md}"» «string:'raw $x'» > out.txt «number:2»>&«number:1»
    \\  «keyword:fi»
    \\«keyword:done»
    \\«keyword:export» PATH=«variable:$HOME»/bin:«variable:$PATH»
    \\«keyword:exit» «variable:$?»
    ,
};

pub const toml = Sample{
    .src =
    \\# The manifest
    \\[package]
    \\name = "docsite"
    \\version = '1.0'
    \\tags = ["a", "b"]
    \\point = { x = 1, y = -2.5 }
    \\dotted.key = true
    \\when = 1979-05-27T07:32:00Z
    \\big = 1_000
    \\off = inf
    \\
    \\[[bin]]
    \\path = """
    \\src/main.zig"""
    ,
    .want =
    \\«comment:# The manifest»
    \\«key:[package]»
    \\«key:name» = «string:"docsite"»
    \\«key:version» = «string:'1.0'»
    \\«key:tags» = [«string:"a"», «string:"b"»]
    \\«key:point» = { «key:x» = «number:1», «key:y» = «number:-2.5» }
    \\«key:dotted».«key:key» = «literal:true»
    \\«key:when» = «number:1979-05-27T07:32:00Z»
    \\«key:big» = «number:1_000»
    \\«key:off» = «number:inf»
    \\
    \\«key:[[bin]]»
    \\«key:path» = «string:"""
    \\src/main.zig"""»
    ,
};

pub const json = Sample{
    .src =
    \\{
    \\  "name": "docsite",
    \\  "size": -12.5e+3,
    \\  "ok": true,
    \\  "none": null,
    \\  "list": [1, 2, "x"]
    \\}
    ,
    .want =
    \\{
    \\  «key:"name"»: «string:"docsite"»,
    \\  «key:"size"»: «number:-12.5e+3»,
    \\  «key:"ok"»: «literal:true»,
    \\  «key:"none"»: «literal:null»,
    \\  «key:"list"»: [«number:1», «number:2», «string:"x"»]
    \\}
    ,
};

pub const python = Sample{
    .src =
    \\@dataclass
    \\class Page(Base):
    \\    """A page of the site."""
    \\    title: str = 'Home'
    \\    size: int = 0x1F
    \\
    \\    def render(self, n=1.5e-3) -> None:
    \\        # Write it.
    \\        return f"{self.title}!" if n else rb'\x00' @ m
    ,
    .want =
    \\«meta:@dataclass»
    \\«keyword:class» «type:Page»(«type:Base»):
    \\    «string:"""A page of the site."""»
    \\    title: «type:str» = «string:'Home'»
    \\    size: «type:int» = «number:0x1F»
    \\
    \\    «keyword:def» render(self, n=«number:1.5e-3») -> «literal:None»:
    \\        «comment:# Write it.»
    \\        «keyword:return» «string:f"{self.title}!"» «keyword:if» n «keyword:else» «string:rb'\x00'» @ m
    ,
};

pub const rust = Sample{
    .src =
    \\#[derive(Debug, Clone)]
    \\pub struct Page<'a> {
    \\    title: &'a str, // the title
    \\}
    \\
    \\/* outer /* inner */ still */
    \\fn main() -> Result<(), Box<dyn Error>> {
    \\    let c = 'x';
    \\    let n: u64 = 0xff_u64 + 1.5e3 as u64;
    \\    let s = r#"raw "quoted""#;
    \\    println!("{} {}", b"bytes", if n != 0 { true } else { false });
    \\    Ok(())
    \\}
    ,
    .want =
    \\«meta:#[derive»(«type:Debug», «type:Clone»)]
    \\«keyword:pub» «keyword:struct» «type:Page»<«meta:'a»> {
    \\    title: &«meta:'a» «type:str», «comment:// the title»
    \\}
    \\
    \\«comment:/* outer /* inner */ still */»
    \\«keyword:fn» main() -> «type:Result»<(), «type:Box»<«keyword:dyn» «type:Error»>> {
    \\    «keyword:let» c = «string:'x'»;
    \\    «keyword:let» n: «type:u64» = «number:0xff_u64» + «number:1.5e3» «keyword:as» «type:u64»;
    \\    «keyword:let» s = «string:r#"raw "quoted""#»;
    \\    «meta:println!»(«string:"{} {}"», «string:b"bytes"», «keyword:if» n != «number:0» { «literal:true» } «keyword:else» { «literal:false» });
    \\    «type:Ok»(())
    \\}
    ,
};

pub const zig = Sample{
    .src =
    \\//! The page module.
    \\const std = @import("std");
    \\
    \\/// A page.
    \\pub const Page = struct {
    \\    title: []const u8 = "untitled\n",
    \\    width: u7 = 0x7f,
    \\    pub fn first(self: Page) ?u8 {
    \\        if (self.title.len == 0) return null;
    \\        const @"type" = 'a';
    \\        _ = @"type";
    \\        return self.title[0];
    \\    }
    \\};
    \\
    \\const help =
    \\    \\usage: page <file>
    \\    \\
    \\;
    ,
    .want =
    \\«comment://! The page module.»
    \\«keyword:const» std = «meta:@import»(«string:"std"»);
    \\
    \\«comment:/// A page.»
    \\«keyword:pub» «keyword:const» «type:Page» = «keyword:struct» {
    \\    title: []«keyword:const» «type:u8» = «string:"untitled\n"»,
    \\    width: «type:u7» = «number:0x7f»,
    \\    «keyword:pub» «keyword:fn» first(self: «type:Page») ?«type:u8» {
    \\        «keyword:if» (self.title.len == «number:0») «keyword:return» «literal:null»;
    \\        «keyword:const» @"type" = «string:'a'»;
    \\        _ = @"type";
    \\        «keyword:return» self.title[«number:0»];
    \\    }
    \\};
    \\
    \\«keyword:const» help =
    \\    «string:\\usage: page <file>»
    \\    «string:\\»
    \\;
    ,
};

pub const mojo = Sample{
    .src =
    \\@value
    \\struct Point(Copyable):
    \\    var x: Int
    \\    alias N = 3
    \\
    \\    fn norm(read self, out r: Float64) raises -> SIMD[DType.float32, 4]:
    \\        return True
    ,
    .want =
    \\«meta:@value»
    \\«keyword:struct» «type:Point»(«type:Copyable»):
    \\    «keyword:var» x: «type:Int»
    \\    «keyword:alias» N = «number:3»
    \\
    \\    «keyword:fn» norm(«keyword:read» self, «keyword:out» r: «type:Float64») «keyword:raises» -> «type:SIMD»[«type:DType».float32, «number:4»]:
    \\        «keyword:return» «literal:True»
    ,
};

pub const sql = Sample{
    .src =
    \\-- Pages by size.
    \\SELECT p.title, CAST(p.size AS BIGINT) AS "size in bytes"
    \\FROM pages p
    \\WHERE p.title LIKE 'It''s%' AND p.size > 1.5e3 OR p.draft IS NOT null
    \\/* newest
    \\   first */
    \\order by p.updated desc limit 10;
    ,
    .want =
    \\«comment:-- Pages by size.»
    \\«keyword:SELECT» p.title, «keyword:CAST»(p.size «keyword:AS» «type:BIGINT») «keyword:AS» "size in bytes"
    \\«keyword:FROM» pages p
    \\«keyword:WHERE» p.title «keyword:LIKE» «string:'It''s%'» «keyword:AND» p.size > «number:1.5e3» «keyword:OR» p.draft «keyword:IS» «keyword:NOT» «literal:null»
    \\«comment:/* newest
    \\   first */»
    \\«keyword:order» «keyword:by» p.updated «keyword:desc» «keyword:limit» «number:10»;
    ,
};

pub const proto = Sample{
    .src =
    \\syntax = "proto3";
    \\package docs.v1;
    \\
    \\import "google/protobuf/empty.proto";
    \\
    \\/* A page of the site. */
    \\message Page {
    \\  string title = 1;
    \\  repeated Section sections = 2 [deprecated = true];
    \\  map<string, int64> counts = 3;
    \\  optional double weight = 4;
    \\}
    \\
    \\service Pages {
    \\  rpc Get(Page) returns (stream Page); // one page
    \\}
    ,
    .want =
    \\«keyword:syntax» = «string:"proto3"»;
    \\«keyword:package» docs.v1;
    \\
    \\«keyword:import» «string:"google/protobuf/empty.proto"»;
    \\
    \\«comment:/* A page of the site. */»
    \\«keyword:message» «type:Page» {
    \\  «type:string» title = «number:1»;
    \\  «keyword:repeated» «type:Section» sections = «number:2» [deprecated = «literal:true»];
    \\  «keyword:map»<«type:string», «type:int64»> counts = «number:3»;
    \\  «keyword:optional» «type:double» weight = «number:4»;
    \\}
    \\
    \\«keyword:service» «type:Pages» {
    \\  «keyword:rpc» «type:Get»(«type:Page») «keyword:returns» («keyword:stream» «type:Page»); «comment:// one page»
    \\}
    ,
};

pub const typescript = Sample{
    .src =
    \\import { readFile } from "node:fs";
    \\
    \\@Component({ selector: 'app' })
    \\export class Page<T> implements Renderable {
    \\  private readonly $el: HTMLElement | null = null;
    \\  count: number = 0x1F + 1_000n;
    \\  /* the title */
    \\  title = `page ${this.count}
    \\second line`;
    \\
    \\  render(): string {
    \\    // one line
    \\    return typeof this.title === "string" ? this.title : undefined;
    \\  }
    \\}
    ,
    .want =
    \\«keyword:import» { readFile } «keyword:from» «string:"node:fs"»;
    \\
    \\«meta:@Component»({ selector: «string:'app'» })
    \\«keyword:export» «keyword:class» «type:Page»<T> «keyword:implements» «type:Renderable» {
    \\  «keyword:private» «keyword:readonly» $el: «type:HTMLElement» | «literal:null» = «literal:null»;
    \\  count: «type:number» = «number:0x1F» + «number:1_000n»;
    \\  «comment:/* the title */»
    \\  title = «string:`page ${this.count}
    \\second line`»;
    \\
    \\  render(): «type:string» {
    \\    «comment:// one line»
    \\    «keyword:return» «keyword:typeof» «keyword:this».title === «string:"string"» ? «keyword:this».title : «literal:undefined»;
    \\  }
    \\}
    ,
};

/// Every sample, for the tests that run each block under every language.
pub const all = [_]Sample{ sh, toml, json, python, rust, zig, mojo, sql, proto, typescript };
