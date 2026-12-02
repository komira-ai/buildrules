; *** IR Dump After PGOInstrumentationUse on [module] ***

define internal { i1, i64 } @"pkg::k::values(::SIMD[DType.int, 1])"(i64 noundef %0, ptr noalias noundef nonnull %1) #0 !dbg !26195 !prof !28276 {
  %3 = alloca ptr, i64 1, align 8, !dbg !26218
  %4 = alloca ptr, i64 1, align 8, !dbg !26218
  %5 = alloca ptr, i64 1, align 8, !dbg !26218
  %6 = alloca ptr, i64 1, align 8, !dbg !26218
  %7 = alloca ptr, i64 1, align 8, !dbg !26218
  %8 = alloca ptr, i64 1, align 8, !dbg !26218
  %9 = icmp eq i64 %0, 0, !dbg !26219
  br i1 %9, label %10, label %48, !dbg !26220, !prof !28279

10:                                               ; preds = %2
  call void asm sideeffect "nop", ""(), !dbg !26206
  br label %11, !dbg !26206

11:                                               ; preds = %10
  call void asm sideeffect "nop", ""(), !dbg !26221
  %12 = call { i1, ptr } @"std::ffi::__init__::_Global::get_or_create_ptr()"(ptr %1), !dbg !26222
  %13 = extractvalue { i1, ptr } %12, 0, !dbg !26222
  %14 = extractvalue { i1, ptr } %12, 1, !dbg !26222
  br i1 %13, label %15, label %16, !dbg !26222, !prof !28230

15:                                               ; preds = %11
  br label %23, !dbg !26222

16:                                               ; preds = %11
  %17 = call ptr @"std::memory::owned_pointer::OwnedPointer::__getitem__()"(ptr %14), !dbg !26223
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !26224
  store ptr %17, ptr %8, align 8, !dbg !26224
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !26224
  call void asm sideeffect "nop", ""(), !dbg !26209
  %18 = getelementptr { i64 }, ptr %17, i32 0, i32 0, !dbg !26225
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !26226
  store ptr %18, ptr %7, align 8, !dbg !26226
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !26226
  br label %19, !dbg !26227

19:                                               ; preds = %16
  %20 = load atomic i64, ptr %18 monotonic, align 8, !dbg !26227
  br label %21, !dbg !26227

21:                                               ; preds = %19
  %22 = phi i64 [ %20, %19 ], !dbg !26227
  br label %23, !dbg !26228

23:                                               ; preds = %15, %21
  %24 = phi i64 [ %22, %21 ], [ undef, %15 ], !dbg !26222
  br label %25, !dbg !26221

25:                                               ; preds = %23
  %26 = phi i1 [ %13, %23 ], !dbg !26206
  %27 = phi i64 [ %24, %23 ], !dbg !26206
  br label %70, !dbg !26206

28:                                               ; preds = %48
  %29 = phi i64 [ undef, %48 ], !dbg !26220
  call void asm sideeffect "nop", ""(), !dbg !26212
  br label %30, !dbg !26212

30:                                               ; preds = %28
  call void asm sideeffect "nop", ""(), !dbg !26229
  %31 = call { i1, ptr } @"std::ffi::__init__::_Global::get_or_create_ptr()"(ptr %1), !dbg !26230
  %32 = extractvalue { i1, ptr } %31, 0, !dbg !26230
  %33 = extractvalue { i1, ptr } %31, 1, !dbg !26230
  br i1 %32, label %34, label %35, !dbg !26230, !prof !28230

34:                                               ; preds = %30
  br label %42, !dbg !26230

35:                                               ; preds = %30
  %36 = call ptr @"std::memory::owned_pointer::OwnedPointer::__getitem__()"(ptr %33), !dbg !26231
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !26232
  store ptr %36, ptr %6, align 8, !dbg !26232
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !26232
  call void asm sideeffect "nop", ""(), !dbg !26213
  %37 = getelementptr { i64 }, ptr %36, i32 0, i32 0, !dbg !26233
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !26234
  store ptr %37, ptr %5, align 8, !dbg !26234
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !26234
  br label %38, !dbg !26235

38:                                               ; preds = %35
  %39 = load atomic i64, ptr %37 monotonic, align 8, !dbg !26235
  br label %40, !dbg !26235

40:                                               ; preds = %38
  %41 = phi i64 [ %39, %38 ], !dbg !26235
  br label %42, !dbg !26236

42:                                               ; preds = %34, %40
  %43 = phi i64 [ %41, %40 ], [ undef, %34 ], !dbg !26230
  br label %44, !dbg !26229

44:                                               ; preds = %42
  %45 = phi i1 [ %32, %42 ], !dbg !26212
  %46 = phi i64 [ %43, %42 ], !dbg !26212
  %47 = select i1 %45, i64 %29, i64 %46, !dbg !26212, !prof !28230
  br label %70, !dbg !26212

48:                                               ; preds = %2
  %49 = icmp eq i64 %0, 1, !dbg !26237
  br i1 %49, label %50, label %28, !dbg !26238, !prof !28245

50:                                               ; preds = %48
  %51 = phi i64 [ undef, %48 ], !dbg !26220
  call void asm sideeffect "nop", ""(), !dbg !26216
  br label %52, !dbg !26216

52:                                               ; preds = %50
  call void asm sideeffect "nop", ""(), !dbg !26239
  %53 = call { i1, ptr } @"std::ffi::__init__::_Global::get_or_create_ptr()"(ptr %1), !dbg !26240
  %54 = extractvalue { i1, ptr } %53, 0, !dbg !26240
  %55 = extractvalue { i1, ptr } %53, 1, !dbg !26240
  br i1 %54, label %56, label %57, !dbg !26240, !prof !28230

56:                                               ; preds = %52
  br label %64, !dbg !26240

57:                                               ; preds = %52
  %58 = call ptr @"std::memory::owned_pointer::OwnedPointer::__getitem__()"(ptr %55), !dbg !26241
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !26242
  store ptr %58, ptr %4, align 8, !dbg !26242
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !26242
  call void asm sideeffect "nop", ""(), !dbg !26217
  %59 = getelementptr { i64 }, ptr %58, i32 0, i32 0, !dbg !26243
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !26244
  store ptr %59, ptr %3, align 8, !dbg !26244
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !26244
  br label %60, !dbg !26245

60:                                               ; preds = %57
  %61 = load atomic i64, ptr %59 monotonic, align 8, !dbg !26245
  br label %62, !dbg !26245

62:                                               ; preds = %60
  %63 = phi i64 [ %61, %60 ], !dbg !26245
  br label %64, !dbg !26246

64:                                               ; preds = %56, %62
  %65 = phi i64 [ %63, %62 ], [ undef, %56 ], !dbg !26240
  br label %66, !dbg !26239

66:                                               ; preds = %64
  %67 = phi i1 [ %54, %64 ], !dbg !26216
  %68 = phi i64 [ %65, %64 ], !dbg !26216
  %69 = select i1 %67, i64 %51, i64 %68, !dbg !26216, !prof !28230
  br label %70, !dbg !26216

70:                                               ; preds = %25, %66, %44
  %71 = phi i1 [ %45, %44 ], [ %67, %66 ], [ %26, %25 ], !dbg !26220
  %72 = phi i64 [ %47, %44 ], [ %69, %66 ], [ %27, %25 ], !dbg !26220
  %73 = insertvalue { i1, i64 } undef, i1 %71, 0, !dbg !26220
  %74 = insertvalue { i1, i64 } %73, i64 %72, 1, !dbg !26220
  ret { i1, i64 } %74, !dbg !26220
}
!1 = distinct !DICompileUnit(language: DW_LANG_Mojo, file: !386, producer: "Mojo", isOptimized: false, runtimeVersion: 0, emissionKind: LineTablesOnly, nameTableKind: None)
!386 = !DIFile(filename: "<unknown>", directory: "")
!388 = !{null}
!389 = !DISubroutineType(cc: DW_CC_normal, types: !388)
!437 = !DIFile(filename: "Mojo/stdlib/std/atomic/atomic.mojo", directory: "")
!1009 = !DIFile(filename: "buck-out/v2/art/cell/src/pkg/__pkg__/0123456789abcdef/src/pkg/k.mojo", directory: "")
!26195 = distinct !DISubprogram(name: "values", linkageName: "pkg::k::values(::SIMD[DType.int, 1])", scope: !1009, file: !1009, line: 60, type: !389, scopeLine: 60, spFlags: DISPFlagDefinition, unit: !1, annotations: !26203)
!26196 = distinct !DILexicalBlock(scope: !26195, file: !1009, line: 62, column: 9)
!26197 = distinct !DISubprogram(name: "read", linkageName: "pkg::k::Cell::read()", scope: !1009, file: !1009, line: 31, type: !389, scopeLine: 31, spFlags: DISPFlagDefinition, unit: !1, annotations: !26205)
!26198 = distinct !DISubprogram(name: "load", linkageName: "std::atomic::atomic::Atomic::load()", scope: !437, file: !437, line: 281, type: !389, scopeLine: 281, spFlags: DISPFlagDefinition, unit: !1, annotations: !26208)
!26199 = distinct !DISubprogram(name: "read", linkageName: "pkg::k::Cell::read()", scope: !1009, file: !1009, line: 31, type: !389, scopeLine: 31, spFlags: DISPFlagDefinition, unit: !1, annotations: !26211)
!26200 = distinct !DILexicalBlock(scope: !26195, file: !1009, line: 64, column: 9)
!26201 = distinct !DISubprogram(name: "read", linkageName: "pkg::k::Cell::read()", scope: !1009, file: !1009, line: 31, type: !389, scopeLine: 31, spFlags: DISPFlagDefinition, unit: !1, annotations: !26215)
!26202 = !{!"mojo_source_name", !"(shortened)"}
!26203 = !{!26202}
!26204 = !{!"mojo_source_name", !"(shortened)"}
!26205 = !{!26204}
!26206 = !DILocation(line: 62, column: 24, scope: !26196)
!26207 = !{!"mojo_source_name", !"(shortened)"}
!26208 = !{!26207}
!26209 = !DILocation(line: 35, column: 58, scope: !26197, inlinedAt: !26206)
!26210 = !{!"mojo_source_name", !"(shortened)"}
!26211 = !{!26210}
!26212 = !DILocation(line: 65, column: 20, scope: !26195)
!26213 = !DILocation(line: 35, column: 58, scope: !26199, inlinedAt: !26212)
!26214 = !{!"mojo_source_name", !"(shortened)"}
!26215 = !{!26214}
!26216 = !DILocation(line: 64, column: 24, scope: !26200)
!26217 = !DILocation(line: 35, column: 58, scope: !26201, inlinedAt: !26216)
!26218 = !DILocation(line: 0, scope: !26195)
!26219 = !DILocation(line: 61, column: 14, scope: !26195)
!26220 = !DILocation(line: 61, column: 5, scope: !26195)
!26221 = !DILocation(line: 32, column: 20, scope: !26197, inlinedAt: !26206)
!26222 = !DILocation(line: 33, column: 43, scope: !26197, inlinedAt: !26206)
!26223 = !DILocation(line: 34, column: 41, scope: !26197, inlinedAt: !26206)
!26224 = !DILocation(line: 34, column: 33, scope: !26197, inlinedAt: !26206)
!26225 = !DILocation(line: 292, column: 69, scope: !26198, inlinedAt: !26209)
!26226 = !DILocation(line: 292, column: 61, scope: !26198, inlinedAt: !26209)
!26227 = !DILocation(line: 292, column: 53, scope: !26198, inlinedAt: !26209)
!26228 = !DILocation(line: 35, column: 9, scope: !26197, inlinedAt: !26206)
!26229 = !DILocation(line: 32, column: 20, scope: !26199, inlinedAt: !26212)
!26230 = !DILocation(line: 33, column: 43, scope: !26199, inlinedAt: !26212)
!26231 = !DILocation(line: 34, column: 41, scope: !26199, inlinedAt: !26212)
!26232 = !DILocation(line: 34, column: 33, scope: !26199, inlinedAt: !26212)
!26233 = !DILocation(line: 292, column: 69, scope: !26198, inlinedAt: !26213)
!26234 = !DILocation(line: 292, column: 61, scope: !26198, inlinedAt: !26213)
!26235 = !DILocation(line: 292, column: 53, scope: !26198, inlinedAt: !26213)
!26236 = !DILocation(line: 35, column: 9, scope: !26199, inlinedAt: !26212)
!26237 = !DILocation(line: 63, column: 16, scope: !26195)
!26238 = !DILocation(line: 63, column: 5, scope: !26195)
!26239 = !DILocation(line: 32, column: 20, scope: !26201, inlinedAt: !26216)
!26240 = !DILocation(line: 33, column: 43, scope: !26201, inlinedAt: !26216)
!26241 = !DILocation(line: 34, column: 41, scope: !26201, inlinedAt: !26216)
!26242 = !DILocation(line: 34, column: 33, scope: !26201, inlinedAt: !26216)
!26243 = !DILocation(line: 292, column: 69, scope: !26198, inlinedAt: !26217)
!26244 = !DILocation(line: 292, column: 61, scope: !26198, inlinedAt: !26217)
!26245 = !DILocation(line: 292, column: 53, scope: !26198, inlinedAt: !26217)
!26246 = !DILocation(line: 35, column: 9, scope: !26201, inlinedAt: !26216)
!28230 = !{!"branch_weights", i32 0, i32 1}
!28245 = !{!"branch_weights", i32 1, i32 1}
!28276 = !{!"function_entry_count", i64 3}
!28279 = !{!"branch_weights", i32 1, i32 2}
