; *** IR Dump After PGOInstrumentationUse on [module] ***

define internal void @"pkg::w::Worker::_fire_idle_hook()"(ptr noalias noundef nonnull %0) #0 !dbg !49097 !prof !131469 {
  %2 = alloca ptr, i64 1, align 8, !dbg !49204
  %3 = alloca ptr, i64 1, align 8, !dbg !49204
  %4 = alloca ptr, i64 1, align 8, !dbg !49204
  %5 = alloca ptr, i64 1, align 8, !dbg !49204
  %6 = alloca ptr, i64 1, align 8, !dbg !49204
  %7 = alloca ptr, i64 1, align 8, !dbg !49204
  %8 = alloca ptr, i64 1, align 8, !dbg !49204
  %9 = alloca ptr, i64 1, align 8, !dbg !49204
  %10 = alloca ptr, i64 1, align 8, !dbg !49204
  %11 = alloca ptr, i64 1, align 8, !dbg !49204
  %12 = alloca ptr, i64 1, align 8, !dbg !49204
  %13 = alloca ptr, i64 1, align 8, !dbg !49204
  %14 = alloca ptr, i64 1, align 8, !dbg !49204
  %15 = alloca ptr, i64 1, align 8, !dbg !49204
  %16 = alloca { ptr, i64, i64 }, i64 1, align 8, !dbg !49204
  %17 = alloca ptr, i64 1, align 8, !dbg !49204
  %18 = alloca ptr, i64 1, align 8, !dbg !49204
  %19 = alloca ptr, i64 1, align 8, !dbg !49204
  %20 = alloca { ptr, i64, i64 }, i64 1, align 8, !dbg !49204
  %21 = alloca { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, i64 1, align 8, !dbg !49204
  %22 = alloca { ptr, ptr, ptr }, i64 1, align 8, !dbg !49204
  %23 = alloca ptr, i64 1, align 8, !dbg !49204
  %24 = alloca ptr, i64 1, align 8, !dbg !49204
  %25 = alloca ptr, i64 1, align 8, !dbg !49204
  %26 = alloca ptr, i64 1, align 8, !dbg !49204
  %27 = alloca ptr, i64 1, align 8, !dbg !49204
  %28 = alloca ptr, i64 1, align 8, !dbg !49204
  %29 = alloca ptr, i64 1, align 8, !dbg !49204
  %30 = alloca ptr, i64 1, align 8, !dbg !49204
  %31 = alloca ptr, i64 1, align 8, !dbg !49204
  %32 = alloca ptr, i64 1, align 8, !dbg !49204
  %33 = alloca ptr, i64 1, align 8, !dbg !49204
  %34 = alloca ptr, i64 1, align 8, !dbg !49204
  %35 = alloca ptr, i64 1, align 8, !dbg !49204
  %36 = alloca ptr, i64 1, align 8, !dbg !49204
  %37 = alloca ptr, i64 1, align 8, !dbg !49204
  %38 = alloca ptr, i64 1, align 8, !dbg !49204
  %39 = alloca ptr, i64 1, align 8, !dbg !49204
  %40 = alloca ptr, i64 1, align 8, !dbg !49204
  %41 = alloca { { { { i64, i64, ptr, i64 } } } }, i64 1, align 8, !dbg !49204
  %42 = alloca ptr, i64 1, align 8, !dbg !49204
  %43 = alloca ptr, i64 1, align 8, !dbg !49204
  %44 = alloca ptr, i64 1, align 8, !dbg !49204
  %45 = alloca ptr, i64 1, align 8, !dbg !49204
  %46 = alloca ptr, i64 1, align 8, !dbg !49204
  %47 = alloca ptr, i64 1, align 8, !dbg !49204
  %48 = alloca ptr, i64 1, align 8, !dbg !49204
  %49 = alloca { { { { i64, i64, ptr, i64 } } } }, i64 1, align 8, !dbg !49204
  %50 = alloca ptr, i64 1, align 8, !dbg !49204
  %51 = alloca ptr, i64 1, align 8, !dbg !49204
  %52 = alloca ptr, i64 1, align 8, !dbg !49204
  %53 = alloca ptr, i64 1, align 8, !dbg !49204
  %54 = alloca ptr, i64 1, align 8, !dbg !49204
  %55 = alloca ptr, i64 1, align 8, !dbg !49204
  %56 = alloca ptr, i64 1, align 8, !dbg !49204
  %57 = alloca ptr, i64 1, align 8, !dbg !49204
  %58 = alloca ptr, i64 1, align 8, !dbg !49204
  %59 = alloca ptr, i64 1, align 8, !dbg !49204
  %60 = alloca ptr, i64 1, align 8, !dbg !49204
  %61 = alloca ptr, i64 1, align 8, !dbg !49204
  %62 = alloca ptr, i64 1, align 8, !dbg !49204
  %63 = alloca ptr, i64 1, align 8, !dbg !49204
  %64 = alloca ptr, i64 1, align 8, !dbg !49204
  %65 = alloca ptr, i64 1, align 8, !dbg !49204
  %66 = alloca ptr, i64 1, align 8, !dbg !49204
  %67 = alloca ptr, i64 1, align 8, !dbg !49204
  %68 = alloca ptr, i64 1, align 8, !dbg !49204
  %69 = alloca { { { { i64, i64, ptr, i64 } } } }, i64 1, align 8, !dbg !49204
  %70 = alloca { { { { i64, i64, ptr, i64 } } } }, i64 1, align 8, !dbg !49204
  %71 = alloca ptr, i64 1, align 8, !dbg !49204
  %72 = alloca ptr, i64 1, align 8, !dbg !49204
  %73 = alloca { ptr }, i64 1, align 8, !dbg !49204
  %74 = alloca { { i64, i64, ptr, i64 } }, i64 1, align 8, !dbg !49204
  %75 = alloca i64, i64 1, align 8, !dbg !49204
  %76 = alloca ptr, i64 1, align 8, !dbg !49204
  %77 = alloca i64, i64 1, align 8, !dbg !49204
  %78 = alloca i64, i64 1, align 8, !dbg !49204
  %79 = alloca ptr, i64 1, align 8, !dbg !49204
  %80 = alloca ptr, i64 1, align 8, !dbg !49204
  %81 = alloca ptr, i64 1, align 8, !dbg !49204
  %82 = alloca ptr, i64 1, align 8, !dbg !49204
  %83 = alloca { ptr, i64, i64 }, i64 1, align 8, !dbg !49204
  %84 = alloca ptr, i64 1, align 8, !dbg !49204
  %85 = alloca ptr, i64 1, align 8, !dbg !49204
  %86 = alloca { ptr }, i64 1, align 8, !dbg !49204
  %87 = alloca { { i64, i64, ptr, i64 } }, i64 1, align 8, !dbg !49204
  %88 = alloca i64, i64 1, align 8, !dbg !49204
  %89 = alloca ptr, i64 1, align 8, !dbg !49204
  %90 = alloca i64, i64 1, align 8, !dbg !49204
  %91 = alloca i64, i64 1, align 8, !dbg !49204
  call void asm sideeffect "nop", ""(), !dbg !49109
  %92 = getelementptr { i16, { { i32, i32, { { { ptr }, { i64 } }, i64 }, { { { { ptr }, { i64 } }, i64 }, { { { ptr }, { i64 } }, i64 }, { { { ptr }, { i64 } }, i64 }, i64, i64, i64, i64 }, { i8 }, { { ptr } }, { { { ptr }, { i64 } }, i64 }, { { { { ptr }, { i64 } }, i64 } } } }, { { ptr } }, { i64, i64, i64, i64, i1, i64, i64, { { ptr } } }, { i16, { { ptr } }, i64 }, i64, { { ptr } }, { { ptr } }, { ptr }, i64, i64, i64, i64, i32, { { { { { ptr, ptr, ptr }, i8 } } } }, i64, { i1, i64, i64, i64, i64, i64, i64, i64, i64, i64, i64, i64 } }, ptr %0, i32 0, i32 14, i32 0, !dbg !49205
  %93 = call i1 @"std::utils::variant::Variant::isa()"(ptr %92), !dbg !49206
  br i1 %93, label %94, label %95, !dbg !49207

94:                                               ; preds = %1
  br label %302, !dbg !49208

95:                                               ; preds = %1
  call void asm sideeffect "nop", ""(), !dbg !49112
  call void asm sideeffect "nop", ""(), !dbg !49113
  %96 = call i1 @"std::utils::variant::Variant::isa()"(ptr %92), !dbg !49209
  br i1 %96, label %97, label %165, !dbg !49210

97:                                               ; preds = %95
  call void @llvm.lifetime.end.p0(ptr %91), !dbg !49114
  call void @llvm.lifetime.start.p0(ptr %91), !dbg !49114
  store i64 775, ptr %91, align 8, !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %90), !dbg !49114
  call void @llvm.lifetime.start.p0(ptr %90), !dbg !49114
  store i64 41, ptr %90, align 8, !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %89), !dbg !49114
  call void @llvm.lifetime.start.p0(ptr %89), !dbg !49114
  store ptr @static_string_7eb8a0d847c63ebf, ptr %89, align 8, !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %88), !dbg !49114
  call void @llvm.lifetime.start.p0(ptr %88), !dbg !49114
  store i64 28, ptr %88, align 8, !dbg !49114
  %98 = insertvalue { ptr, ptr, ptr, ptr } undef, ptr %91, 0, !dbg !49114
  %99 = insertvalue { ptr, ptr, ptr, ptr } %98, ptr %90, 1, !dbg !49114
  %100 = insertvalue { ptr, ptr, ptr, ptr } %99, ptr %89, 2, !dbg !49114
  %101 = insertvalue { ptr, ptr, ptr, ptr } %100, ptr %88, 3, !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %87), !dbg !49114
  call void @llvm.lifetime.start.p0(ptr %87), !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %86), !dbg !49114
  call void @llvm.lifetime.start.p0(ptr %86), !dbg !49114
  call void @"std::builtin::tuple::closure$Tuple::__init__()"(ptr %87, ptr %86), !dbg !49114
  call void @"std::builtin::variadics::VariadicPack::consume_elements()"({ ptr, ptr, ptr, ptr } %101, ptr %86), !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %86), !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %88), !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %89), !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %90), !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %91), !dbg !49114
  %102 = getelementptr { { i64, i64, ptr, i64 } }, ptr %87, i32 0, i32 0, i32 0, !dbg !49114
  %103 = load i64, ptr %102, align 8, !dbg !49114
  %104 = getelementptr { { i64, i64, ptr, i64 } }, ptr %87, i32 0, i32 0, i32 1, !dbg !49114
  %105 = load i64, ptr %104, align 8, !dbg !49114
  %106 = getelementptr { { i64, i64, ptr, i64 } }, ptr %87, i32 0, i32 0, i32 2, !dbg !49114
  %107 = load ptr, ptr %106, align 8, !dbg !49114
  %108 = getelementptr { { i64, i64, ptr, i64 } }, ptr %87, i32 0, i32 0, i32 3, !dbg !49114
  %109 = load i64, ptr %108, align 8, !dbg !49114
  call void asm sideeffect "nop", ""(), !dbg !49114
  call void @llvm.lifetime.end.p0(ptr %85), !dbg !49211
  store ptr %107, ptr %85, align 8, !dbg !49212
  call void @llvm.lifetime.end.p0(ptr %85), !dbg !49211
  call void asm sideeffect "nop", ""(), !dbg !49114
  call void asm sideeffect "nop", ""(), !dbg !49213
  call void asm sideeffect "nop", ""(), !dbg !49115
  call void @llvm.lifetime.end.p0(ptr %84), !dbg !49214
  store ptr %107, ptr %84, align 8, !dbg !49215
  call void @llvm.lifetime.end.p0(ptr %84), !dbg !49214
  call void asm sideeffect "nop", ""(), !dbg !49114
  %110 = insertvalue { ptr, i64 } undef, ptr %107, 0, !dbg !49216
  %111 = insertvalue { ptr, i64 } %110, i64 %109, 1, !dbg !49216
  call void asm sideeffect "nop", ""(), !dbg !49114
  %112 = insertvalue { i64, i64, { ptr, i64 } } undef, i64 %103, 0, !dbg !49217
  %113 = insertvalue { i64, i64, { ptr, i64 } } %112, i64 %105, 1, !dbg !49217
  %114 = insertvalue { i64, i64, { ptr, i64 } } %113, { ptr, i64 } %111, 2, !dbg !49217
  call void @llvm.lifetime.end.p0(ptr %83), !dbg !49116
  call void @llvm.lifetime.start.p0(ptr %83), !dbg !49116
  %115 = getelementptr { ptr, i64, i64 }, ptr %83, i32 0, i32 1, !dbg !49116
  store i64 192, ptr %115, align 8, !dbg !49116
  %116 = getelementptr { ptr, i64, i64 }, ptr %83, i32 0, i32 0, !dbg !49116
  call void asm sideeffect "nop", ""(), !dbg !49116
  call void @llvm.lifetime.end.p0(ptr %82), !dbg !49218
  store ptr @static_string_f9c5d72f244f07d1, ptr %82, align 8, !dbg !49219
  call void @llvm.lifetime.end.p0(ptr %82), !dbg !49218
  call void asm sideeffect "nop", ""(), !dbg !49116
  call void asm sideeffect "nop", ""(), !dbg !49220
  call void asm sideeffect "nop", ""(), !dbg !49117
  call void @llvm.lifetime.end.p0(ptr %81), !dbg !49221
  store ptr @static_string_f9c5d72f244f07d1, ptr %81, align 8, !dbg !49222
  call void @llvm.lifetime.end.p0(ptr %81), !dbg !49221
  call void @llvm.lifetime.end.p0(ptr %80), !dbg !49116
  store ptr @static_string_f9c5d72f244f07d1, ptr %80, align 8, !dbg !49116
  call void @llvm.lifetime.end.p0(ptr %80), !dbg !49116
  call void @llvm.lifetime.end.p0(ptr %79), !dbg !49116
  store ptr @static_string_f9c5d72f244f07d1, ptr %79, align 8, !dbg !49116
  call void @llvm.lifetime.end.p0(ptr %79), !dbg !49116
  store ptr @static_string_f9c5d72f244f07d1, ptr %116, align 8, !dbg !49116
  %117 = getelementptr { ptr, i64, i64 }, ptr %83, i32 0, i32 2, !dbg !49116
  store i64 2305843009213693952, ptr %117, align 8, !dbg !49116
  %118 = call { { { { { { i64, i64, ptr, i64 } } } } } } @"std::collections::optional::Optional::__init__()"({ i64, i64, { ptr, i64 } } %114), !dbg !49114
  call void asm sideeffect "nop", ""(), !dbg !49118
  call void asm sideeffect "nop", ""(), !dbg !49119
  %119 = extractvalue { { { { { { i64, i64, ptr, i64 } } } } } } %118, 0, 0, !dbg !49223
  call void @llvm.lifetime.end.p0(ptr %78), !dbg !49120
  call void @llvm.lifetime.start.p0(ptr %78), !dbg !49120
  store i64 656, ptr %78, align 8, !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %77), !dbg !49120
  call void @llvm.lifetime.start.p0(ptr %77), !dbg !49120
  store i64 18, ptr %77, align 8, !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %76), !dbg !49120
  call void @llvm.lifetime.start.p0(ptr %76), !dbg !49120
  store ptr @static_string_9666ae927de9d049, ptr %76, align 8, !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %75), !dbg !49120
  call void @llvm.lifetime.start.p0(ptr %75), !dbg !49120
  store i64 41, ptr %75, align 8, !dbg !49120
  %120 = insertvalue { ptr, ptr, ptr, ptr } undef, ptr %78, 0, !dbg !49120
  %121 = insertvalue { ptr, ptr, ptr, ptr } %120, ptr %77, 1, !dbg !49120
  %122 = insertvalue { ptr, ptr, ptr, ptr } %121, ptr %76, 2, !dbg !49120
  %123 = insertvalue { ptr, ptr, ptr, ptr } %122, ptr %75, 3, !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %74), !dbg !49120
  call void @llvm.lifetime.start.p0(ptr %74), !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %73), !dbg !49120
  call void @llvm.lifetime.start.p0(ptr %73), !dbg !49120
  call void @"std::builtin::tuple::closure$Tuple::__init__()"(ptr %74, ptr %73), !dbg !49120
  call void @"std::builtin::variadics::VariadicPack::consume_elements()"({ ptr, ptr, ptr, ptr } %123, ptr %73), !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %73), !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %75), !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %76), !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %77), !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %78), !dbg !49120
  %124 = getelementptr { { i64, i64, ptr, i64 } }, ptr %74, i32 0, i32 0, i32 0, !dbg !49120
  %125 = load i64, ptr %124, align 8, !dbg !49120
  %126 = getelementptr { { i64, i64, ptr, i64 } }, ptr %74, i32 0, i32 0, i32 1, !dbg !49120
  %127 = load i64, ptr %126, align 8, !dbg !49120
  %128 = getelementptr { { i64, i64, ptr, i64 } }, ptr %74, i32 0, i32 0, i32 2, !dbg !49120
  %129 = load ptr, ptr %128, align 8, !dbg !49120
  %130 = getelementptr { { i64, i64, ptr, i64 } }, ptr %74, i32 0, i32 0, i32 3, !dbg !49120
  %131 = load i64, ptr %130, align 8, !dbg !49120
  call void asm sideeffect "nop", ""(), !dbg !49120
  call void @llvm.lifetime.end.p0(ptr %72), !dbg !49224
  store ptr %129, ptr %72, align 8, !dbg !49225
  call void @llvm.lifetime.end.p0(ptr %72), !dbg !49224
  call void asm sideeffect "nop", ""(), !dbg !49120
  call void asm sideeffect "nop", ""(), !dbg !49226
  call void asm sideeffect "nop", ""(), !dbg !49121
  call void @llvm.lifetime.end.p0(ptr %71), !dbg !49227
  store ptr %129, ptr %71, align 8, !dbg !49228
  call void @llvm.lifetime.end.p0(ptr %71), !dbg !49227
  call void asm sideeffect "nop", ""(), !dbg !49120
  %132 = insertvalue { ptr, i64 } undef, ptr %129, 0, !dbg !49229
  %133 = insertvalue { ptr, i64 } %132, i64 %131, 1, !dbg !49229
  call void asm sideeffect "nop", ""(), !dbg !49120
  %134 = insertvalue { i64, i64, { ptr, i64 } } undef, i64 %125, 0, !dbg !49230
  %135 = insertvalue { i64, i64, { ptr, i64 } } %134, i64 %127, 1, !dbg !49230
  %136 = insertvalue { i64, i64, { ptr, i64 } } %135, { ptr, i64 } %133, 2, !dbg !49230
  call void asm sideeffect "nop", ""(), !dbg !49122
  call void @llvm.lifetime.start.p0(ptr %70), !dbg !49231
  store { { { { i64, i64, ptr, i64 } } } } %119, ptr %70, align 8, !dbg !49231
  call void asm sideeffect "nop", ""(), !dbg !49123
  call void @llvm.lifetime.start.p0(ptr %69), !dbg !49232
  store { { { { i64, i64, ptr, i64 } } } } %119, ptr %69, align 8, !dbg !49232
  call void @"std::utils::variant::_NichedOptionalStorage::_check()"(), !dbg !49233
  call void asm sideeffect "nop", ""(), !dbg !49124
  %137 = getelementptr { { { { i64, i64, ptr, i64 } } } }, ptr %69, i32 0, i32 0, i32 0, !dbg !49234
  call void @llvm.lifetime.end.p0(ptr %68), !dbg !49235
  store ptr %137, ptr %68, align 8, !dbg !49235
  call void @llvm.lifetime.end.p0(ptr %68), !dbg !49235
  call void asm sideeffect "nop", ""(), !dbg !49125
  call void asm sideeffect "nop", ""(), !dbg !49236
  call void asm sideeffect "nop", ""(), !dbg !49126
  call void @llvm.lifetime.end.p0(ptr %67), !dbg !49237
  store ptr %137, ptr %67, align 8, !dbg !49238
  call void @llvm.lifetime.end.p0(ptr %67), !dbg !49237
  call void @llvm.lifetime.end.p0(ptr %66), !dbg !49239
  store ptr %137, ptr %66, align 8, !dbg !49239
  call void @llvm.lifetime.end.p0(ptr %66), !dbg !49239
  call void asm sideeffect "nop", ""(), !dbg !49127
  call void asm sideeffect "nop", ""(), !dbg !49128
  call void asm sideeffect "nop", ""(), !dbg !49129
  %138 = getelementptr { { i64, i64, ptr, i64 } }, ptr %137, i32 0, i32 0, !dbg !49240
  call void @llvm.lifetime.end.p0(ptr %65), !dbg !49241
  store ptr %138, ptr %65, align 8, !dbg !49241
  call void @llvm.lifetime.end.p0(ptr %65), !dbg !49241
  call void @llvm.lifetime.end.p0(ptr %64), !dbg !49242
  store ptr %138, ptr %64, align 8, !dbg !49242
  call void @llvm.lifetime.end.p0(ptr %64), !dbg !49242
  call void asm sideeffect "nop", ""(), !dbg !49130
  call void asm sideeffect "nop", ""(), !dbg !49243
  call void asm sideeffect "nop", ""(), !dbg !49131
  call void @llvm.lifetime.end.p0(ptr %63), !dbg !49244
  store ptr %138, ptr %63, align 8, !dbg !49245
  call void @llvm.lifetime.end.p0(ptr %63), !dbg !49244
  %139 = getelementptr { { { i64, i64, { ptr, i64 } } } }, ptr %138, i32 0, i32 0, i32 0, !dbg !49246
  call void @llvm.lifetime.end.p0(ptr %62), !dbg !49246
  store ptr %139, ptr %62, align 8, !dbg !49246
  call void @llvm.lifetime.end.p0(ptr %62), !dbg !49246
  call void @llvm.lifetime.end.p0(ptr %61), !dbg !49246
  store ptr %139, ptr %61, align 8, !dbg !49246
  call void @llvm.lifetime.end.p0(ptr %61), !dbg !49246
  call void @llvm.lifetime.end.p0(ptr %60), !dbg !49247
  store ptr %139, ptr %60, align 8, !dbg !49247
  call void @llvm.lifetime.end.p0(ptr %60), !dbg !49247
  call void asm sideeffect "nop", ""(), !dbg !49132
  call void asm sideeffect "nop", ""(), !dbg !49248
  call void asm sideeffect "nop", ""(), !dbg !49133
  call void @llvm.lifetime.end.p0(ptr %59), !dbg !49249
  store ptr %139, ptr %59, align 8, !dbg !49250
  call void @llvm.lifetime.end.p0(ptr %59), !dbg !49249
  call void @llvm.lifetime.end.p0(ptr %58), !dbg !49251
  store ptr %139, ptr %58, align 8, !dbg !49251
  call void @llvm.lifetime.end.p0(ptr %58), !dbg !49251
  call void asm sideeffect "nop", ""(), !dbg !49134
  call void asm sideeffect "nop", ""(), !dbg !49135
  call void asm sideeffect "nop", ""(), !dbg !49136
  call void asm sideeffect "nop", ""(), !dbg !49252
  call void asm sideeffect "nop", ""(), !dbg !49137
  call void @llvm.lifetime.end.p0(ptr %57), !dbg !49253
  store ptr %139, ptr %57, align 8, !dbg !49254
  call void @llvm.lifetime.end.p0(ptr %57), !dbg !49253
  call void asm sideeffect "nop", ""(), !dbg !49138
  call void asm sideeffect "nop", ""(), !dbg !49138
  call void @llvm.lifetime.end.p0(ptr %56), !dbg !49255
  store ptr %139, ptr %56, align 8, !dbg !49256
  call void @llvm.lifetime.end.p0(ptr %56), !dbg !49255
  call void asm sideeffect "nop", ""(), !dbg !49139
  call void asm sideeffect "nop", ""(), !dbg !49257
  call void asm sideeffect "nop", ""(), !dbg !49140
  call void @llvm.lifetime.end.p0(ptr %55), !dbg !49258
  store ptr %139, ptr %55, align 8, !dbg !49259
  call void @llvm.lifetime.end.p0(ptr %55), !dbg !49258
  %140 = load i64, ptr %139, align 8, !dbg !49260
  %141 = icmp eq i64 %140, -1, !dbg !49261
  %142 = select i1 %141, { i64 } zeroinitializer, { i64 } { i64 -1 }, !dbg !49262
  br i1 %141, label %143, label %144, !dbg !49262

143:                                              ; preds = %97
  call void asm sideeffect "nop", ""(), !dbg !49263
  br label %145, !dbg !49262

144:                                              ; preds = %97
  br label %145, !dbg !49262

145:                                              ; preds = %143, %144
  call void asm sideeffect "nop", ""(), !dbg !49141
  %146 = extractvalue { i64 } %142, 0, !dbg !49264
  %147 = icmp eq i64 %146, -1, !dbg !49265
  br i1 %147, label %148, label %154, !dbg !49266

148:                                              ; preds = %145
  call void asm sideeffect "nop", ""(), !dbg !49142
  call void @"std::utils::variant::_NichedOptionalStorage::_check()"(), !dbg !49267
  call void asm sideeffect "nop", ""(), !dbg !49143
  %149 = getelementptr { { { { i64, i64, ptr, i64 } } } }, ptr %70, i32 0, i32 0, i32 0, !dbg !49268
  call void @llvm.lifetime.end.p0(ptr %54), !dbg !49269
  store ptr %149, ptr %54, align 8, !dbg !49269
  call void @llvm.lifetime.end.p0(ptr %54), !dbg !49269
  call void asm sideeffect "nop", ""(), !dbg !49144
  call void asm sideeffect "nop", ""(), !dbg !49270
  call void asm sideeffect "nop", ""(), !dbg !49145
  call void @llvm.lifetime.end.p0(ptr %53), !dbg !49271
  store ptr %149, ptr %53, align 8, !dbg !49272
  call void @llvm.lifetime.end.p0(ptr %53), !dbg !49271
  call void @llvm.lifetime.end.p0(ptr %52), !dbg !49273
  store ptr %149, ptr %52, align 8, !dbg !49273
  call void @llvm.lifetime.end.p0(ptr %52), !dbg !49273
  call void asm sideeffect "nop", ""(), !dbg !49146
  call void asm sideeffect "nop", ""(), !dbg !49274
  call void asm sideeffect "nop", ""(), !dbg !49147
  call void @llvm.lifetime.end.p0(ptr %51), !dbg !49275
  store ptr %149, ptr %51, align 8, !dbg !49276
  call void @llvm.lifetime.end.p0(ptr %51), !dbg !49275
  call void @llvm.lifetime.end.p0(ptr %50), !dbg !49277
  store ptr %149, ptr %50, align 8, !dbg !49277
  call void @llvm.lifetime.end.p0(ptr %50), !dbg !49277
  %150 = load { { { i64, i64, { ptr, i64 } } } }, ptr %149, align 8, !dbg !49278
  call void asm sideeffect "nop", ""(), !dbg !49278
  call void asm sideeffect "nop", ""(), !dbg !49148
  call void @llvm.lifetime.start.p0(ptr %49), !dbg !49279
  call void @"std::utils::variant::_NichedOptionalStorage::_check()"(), !dbg !49280
  call void asm sideeffect "nop", ""(), !dbg !49149
  call void asm sideeffect "nop", ""(), !dbg !49281
  call void asm sideeffect "nop", ""(), !dbg !49150
  %151 = getelementptr { { { { i64, i64, ptr, i64 } } } }, ptr %49, i32 0, i32 0, i32 0, !dbg !49282
  call void @llvm.lifetime.end.p0(ptr %48), !dbg !49283
  store ptr %151, ptr %48, align 8, !dbg !49283
  call void @llvm.lifetime.end.p0(ptr %48), !dbg !49283
  call void asm sideeffect "nop", ""(), !dbg !49151
  call void asm sideeffect "nop", ""(), !dbg !49284
  call void asm sideeffect "nop", ""(), !dbg !49152
  call void @llvm.lifetime.end.p0(ptr %47), !dbg !49285
  store ptr %151, ptr %47, align 8, !dbg !49286
  call void @llvm.lifetime.end.p0(ptr %47), !dbg !49285
  call void @llvm.lifetime.end.p0(ptr %46), !dbg !49287
  store ptr %151, ptr %46, align 8, !dbg !49287
  call void @llvm.lifetime.end.p0(ptr %46), !dbg !49287
  call void asm sideeffect "nop", ""(), !dbg !49153
  call void asm sideeffect "nop", ""(), !dbg !49154
  %152 = getelementptr { { i64, i64, ptr, i64 } }, ptr %151, i32 0, i32 0, !dbg !49288
  call void @llvm.lifetime.end.p0(ptr %45), !dbg !49289
  store ptr %152, ptr %45, align 8, !dbg !49289
  call void @llvm.lifetime.end.p0(ptr %45), !dbg !49289
  call void @llvm.lifetime.end.p0(ptr %44), !dbg !49290
  store ptr %152, ptr %44, align 8, !dbg !49290
  call void @llvm.lifetime.end.p0(ptr %44), !dbg !49290
  call void asm sideeffect "nop", ""(), !dbg !49155
  call void asm sideeffect "nop", ""(), !dbg !49291
  call void asm sideeffect "nop", ""(), !dbg !49156
  call void @llvm.lifetime.end.p0(ptr %43), !dbg !49292
  store ptr %152, ptr %43, align 8, !dbg !49293
  call void @llvm.lifetime.end.p0(ptr %43), !dbg !49292
  call void asm sideeffect "nop", ""(), !dbg !49157
  call void asm sideeffect "nop", ""(), !dbg !49158
  call void asm sideeffect "nop", ""(), !dbg !49294
  call void asm sideeffect "nop", ""(), !dbg !49159
  call void @llvm.lifetime.end.p0(ptr %42), !dbg !49295
  store ptr %152, ptr %42, align 8, !dbg !49296
  call void @llvm.lifetime.end.p0(ptr %42), !dbg !49295
  call void asm sideeffect "nop", ""(), !dbg !49297
  store { { { i64, i64, { ptr, i64 } } } } %150, ptr %152, align 8, !dbg !49298
  %153 = load { { { { i64, i64, ptr, i64 } } } }, ptr %49, align 8, !dbg !49299
  call void @llvm.lifetime.end.p0(ptr %49), !dbg !49279
  br label %159, !dbg !49266

154:                                              ; preds = %145
  call void asm sideeffect "nop", ""(), !dbg !49160
  call void @llvm.lifetime.start.p0(ptr %41), !dbg !49300
  call void asm sideeffect "nop", ""(), !dbg !49161
  call void asm sideeffect "nop", ""(), !dbg !49301
  call void asm sideeffect "nop", ""(), !dbg !49162
  %155 = getelementptr { { { { i64, i64, ptr, i64 } } } }, ptr %41, i32 0, i32 0, i32 0, !dbg !49302
  call void @llvm.lifetime.end.p0(ptr %40), !dbg !49303
  store ptr %155, ptr %40, align 8, !dbg !49303
  call void @llvm.lifetime.end.p0(ptr %40), !dbg !49303
  call void asm sideeffect "nop", ""(), !dbg !49163
  call void asm sideeffect "nop", ""(), !dbg !49304
  call void asm sideeffect "nop", ""(), !dbg !49164
  call void @llvm.lifetime.end.p0(ptr %39), !dbg !49305
  store ptr %155, ptr %39, align 8, !dbg !49306
  call void @llvm.lifetime.end.p0(ptr %39), !dbg !49305
  call void @llvm.lifetime.end.p0(ptr %38), !dbg !49307
  store ptr %155, ptr %38, align 8, !dbg !49307
  call void @llvm.lifetime.end.p0(ptr %38), !dbg !49307
  call void asm sideeffect "nop", ""(), !dbg !49165
  call void asm sideeffect "nop", ""(), !dbg !49166
  call void asm sideeffect "nop", ""(), !dbg !49167
  %156 = getelementptr { { i64, i64, ptr, i64 } }, ptr %155, i32 0, i32 0, !dbg !49308
  call void @llvm.lifetime.end.p0(ptr %37), !dbg !49309
  store ptr %156, ptr %37, align 8, !dbg !49309
  call void @llvm.lifetime.end.p0(ptr %37), !dbg !49309
  call void @llvm.lifetime.end.p0(ptr %36), !dbg !49310
  store ptr %156, ptr %36, align 8, !dbg !49310
  call void @llvm.lifetime.end.p0(ptr %36), !dbg !49310
  call void asm sideeffect "nop", ""(), !dbg !49168
  call void asm sideeffect "nop", ""(), !dbg !49311
  call void asm sideeffect "nop", ""(), !dbg !49169
  call void @llvm.lifetime.end.p0(ptr %35), !dbg !49312
  store ptr %156, ptr %35, align 8, !dbg !49313
  call void @llvm.lifetime.end.p0(ptr %35), !dbg !49312
  %157 = getelementptr { { { i64, i64, { ptr, i64 } } } }, ptr %156, i32 0, i32 0, i32 0, !dbg !49314
  call void @llvm.lifetime.end.p0(ptr %34), !dbg !49314
  store ptr %157, ptr %34, align 8, !dbg !49314
  call void @llvm.lifetime.end.p0(ptr %34), !dbg !49314
  call void @llvm.lifetime.end.p0(ptr %33), !dbg !49314
  store ptr %157, ptr %33, align 8, !dbg !49314
  call void @llvm.lifetime.end.p0(ptr %33), !dbg !49314
  call void @llvm.lifetime.end.p0(ptr %32), !dbg !49315
  store ptr %157, ptr %32, align 8, !dbg !49315
  call void @llvm.lifetime.end.p0(ptr %32), !dbg !49315
  call void asm sideeffect "nop", ""(), !dbg !49170
  call void asm sideeffect "nop", ""(), !dbg !49316
  call void asm sideeffect "nop", ""(), !dbg !49171
  call void @llvm.lifetime.end.p0(ptr %31), !dbg !49317
  store ptr %157, ptr %31, align 8, !dbg !49318
  call void @llvm.lifetime.end.p0(ptr %31), !dbg !49317
  call void @llvm.lifetime.end.p0(ptr %30), !dbg !49319
  store ptr %157, ptr %30, align 8, !dbg !49319
  call void @llvm.lifetime.end.p0(ptr %30), !dbg !49319
  call void asm sideeffect "nop", ""(), !dbg !49172
  call void asm sideeffect "nop", ""(), !dbg !49173
  call void asm sideeffect "nop", ""(), !dbg !49174
  call void asm sideeffect "nop", ""(), !dbg !49320
  call void asm sideeffect "nop", ""(), !dbg !49175
  call void @llvm.lifetime.end.p0(ptr %29), !dbg !49321
  store ptr %157, ptr %29, align 8, !dbg !49322
  call void @llvm.lifetime.end.p0(ptr %29), !dbg !49321
  call void asm sideeffect "nop", ""(), !dbg !49176
  call void asm sideeffect "nop", ""(), !dbg !49176
  call void @llvm.lifetime.end.p0(ptr %28), !dbg !49323
  store ptr %157, ptr %28, align 8, !dbg !49324
  call void @llvm.lifetime.end.p0(ptr %28), !dbg !49323
  call void asm sideeffect "nop", ""(), !dbg !49177
  call void asm sideeffect "nop", ""(), !dbg !49325
  call void asm sideeffect "nop", ""(), !dbg !49178
  call void @llvm.lifetime.end.p0(ptr %27), !dbg !49326
  store ptr %157, ptr %27, align 8, !dbg !49327
  call void @llvm.lifetime.end.p0(ptr %27), !dbg !49326
  call void asm sideeffect "nop", ""(), !dbg !49179
  call void asm sideeffect "nop", ""(), !dbg !49180
  call void asm sideeffect "nop", ""(), !dbg !49328
  call void asm sideeffect "nop", ""(), !dbg !49181
  call void @llvm.lifetime.end.p0(ptr %26), !dbg !49329
  store ptr %157, ptr %26, align 8, !dbg !49330
  call void @llvm.lifetime.end.p0(ptr %26), !dbg !49329
  call void asm sideeffect "nop", ""(), !dbg !49331
  store i64 -1, ptr %157, align 8, !dbg !49332
  %158 = load { { { { i64, i64, ptr, i64 } } } }, ptr %41, align 8, !dbg !49333
  call void @llvm.lifetime.end.p0(ptr %41), !dbg !49300
  br label %159, !dbg !49266

159:                                              ; preds = %148, %154
  %160 = phi { { { { i64, i64, ptr, i64 } } } } [ %158, %154 ], [ %153, %148 ], !dbg !49266
  %161 = insertvalue { { { { { i64, i64, ptr, i64 } } } } } undef, { { { { i64, i64, ptr, i64 } } } } %160, 0, !dbg !49334
  %162 = insertvalue { { { { { { i64, i64, ptr, i64 } } } } } } undef, { { { { { i64, i64, ptr, i64 } } } } } %161, 0, !dbg !49334
  %163 = call { i64, i64, { ptr, i64 } } @"std::collections::optional::Optional::or_else()"({ { { { { { i64, i64, ptr, i64 } } } } } } %162, { i64, i64, { ptr, i64 } } %136), !dbg !49334
  call void @"std::os::os::_abort_report()"({ i64, i64, { ptr, i64 } } %163, ptr %83), !dbg !49335
  call void asm sideeffect "nop", ""(), !dbg !49182
  call void @"std::_plugin::_trait::PluginHooks::abort_fn()"(), !dbg !49336
  call void asm sideeffect "nop", ""(), !dbg !49183
  call void @llvm.trap(), !dbg !49337
  br label %164, !dbg !49338

164:                                              ; preds = %164, %159
  br label %164, !dbg !49338

165:                                              ; preds = %95
  call void asm sideeffect "nop", ""(), !dbg !49186
  call void asm sideeffect "nop", ""(), !dbg !49189
  %166 = call ptr @"std::utils::variant::Variant::_unsafe_ptr()"(ptr %92), !dbg !49339
  %167 = getelementptr { { { ptr, ptr, ptr } } }, ptr %166, i32 0, i32 0, i32 0, !dbg !49340
  call void @llvm.lifetime.end.p0(ptr %25), !dbg !49340
  store ptr %167, ptr %25, align 8, !dbg !49340
  call void @llvm.lifetime.end.p0(ptr %25), !dbg !49340
  call void @llvm.lifetime.end.p0(ptr %24), !dbg !49340
  store ptr %167, ptr %24, align 8, !dbg !49340
  call void @llvm.lifetime.end.p0(ptr %24), !dbg !49340
  call void @llvm.lifetime.end.p0(ptr %23), !dbg !49341
  store ptr %167, ptr %23, align 8, !dbg !49341
  call void @llvm.lifetime.end.p0(ptr %23), !dbg !49341
  call void asm sideeffect "nop", ""(), !dbg !49342
  call void @llvm.lifetime.end.p0(ptr %22), !dbg !49343
  call void @llvm.lifetime.start.p0(ptr %22), !dbg !49112
  call void @llvm.memcpy.p0.p0.i64(ptr %22, ptr %167, i64 24, i1 false), !dbg !49112
  %168 = getelementptr { i16, { { i32, i32, { { { ptr }, { i64 } }, i64 }, { { { { ptr }, { i64 } }, i64 }, { { { ptr }, { i64 } }, i64 }, { { { ptr }, { i64 } }, i64 }, i64, i64, i64, i64 }, { i8 }, { { ptr } }, { { { ptr }, { i64 } }, i64 }, { { { { ptr }, { i64 } }, i64 } } } }, { { ptr } }, { i64, i64, i64, i64, i1, i64, i64, { { ptr } } }, { i16, { { ptr } }, i64 }, i64, { { ptr } }, { { ptr } }, { ptr }, i64, i64, i64, i64, i32, { { { { { ptr, ptr, ptr }, i8 } } } }, i64, { i1, i64, i64, i64, i64, i64, i64, i64, i64, i64, i64, i64 } }, ptr %0, i32 0, i32 0, !dbg !49344
  %169 = load i16, ptr %168, align 2, !dbg !49344
  br label %170, !dbg !49345

170:                                              ; preds = %185, %165
  %171 = phi i64 [ 0, %165 ], [ %186, %185 ], !dbg !49345
  %172 = icmp slt i64 %171, 1, !dbg !49346
  br i1 %172, label %173, label %179, !dbg !49345

173:                                              ; preds = %170
  call void @llvm.lifetime.end.p0(ptr %21), !dbg !49347
  call void @llvm.lifetime.start.p0(ptr %21), !dbg !49193
  call void asm sideeffect "nop", ""(), !dbg !49193
  %174 = getelementptr { ptr, ptr, ptr }, ptr %22, i32 0, i32 1, !dbg !49348
  %175 = getelementptr { ptr, ptr, ptr }, ptr %22, i32 0, i32 0, !dbg !49349
  %176 = load ptr, ptr %174, align 8, !dbg !49350
  %177 = load ptr, ptr %175, align 8, !dbg !49349
  %178 = call i1 %176(ptr %177, i16 %169, ptr %21), !dbg !49350
  br i1 %178, label %180, label %185, !dbg !49193

179:                                              ; preds = %170
  call void @llvm.lifetime.end.p0(ptr %22), !dbg !49345
  br label %301, !dbg !49345

180:                                              ; preds = %173
  call void @llvm.lifetime.end.p0(ptr %22), !dbg !49193
  call void @llvm.lifetime.end.p0(ptr %20), !dbg !49194
  call void @llvm.lifetime.start.p0(ptr %20), !dbg !49194
  call void @"std::collections::string::string::String::__init__()"(ptr %21, { ptr, i64 } { ptr @static_string_c44bdff4074eecdb, i64 0 }, { ptr, i64 } { ptr @static_string_c44bdff4074eecdb, i64 0 }, ptr %20), !dbg !49194
  %181 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 0, i32 2, !dbg !49194
  %182 = load i64, ptr %181, align 8, !dbg !49194
  %183 = and i64 %182, 4611686018427387904, !dbg !49194
  %184 = icmp ne i64 %183, 0, !dbg !49194
  br i1 %184, label %187, label %220, !dbg !49194

185:                                              ; preds = %173
  call void @llvm.lifetime.end.p0(ptr %21), !dbg !49193
  %186 = add i64 %171, 1, !dbg !49351
  br label %170, !dbg !49345

187:                                              ; preds = %180
  %188 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 0, i32 0, !dbg !49194
  %189 = load ptr, ptr %188, align 8, !dbg !49194
  call void asm sideeffect "nop", ""(), !dbg !49194
  %190 = getelementptr inbounds i8, ptr %189, i32 -8, !dbg !49194
  call void asm sideeffect "nop", ""(), !dbg !49194
  call void @llvm.lifetime.end.p0(ptr %19), !dbg !49352
  store ptr %190, ptr %19, align 8, !dbg !49353
  call void @llvm.lifetime.end.p0(ptr %19), !dbg !49352
  call void asm sideeffect "nop", ""(), !dbg !49194
  call void asm sideeffect "nop", ""(), !dbg !49354
  call void asm sideeffect "nop", ""(), !dbg !49195
  call void @llvm.lifetime.end.p0(ptr %18), !dbg !49355
  store ptr %190, ptr %18, align 8, !dbg !49356
  call void @llvm.lifetime.end.p0(ptr %18), !dbg !49355
  call void asm sideeffect "nop", ""(), !dbg !49194
  %191 = getelementptr { i64 }, ptr %190, i32 0, i32 0, !dbg !49357
  call void @llvm.lifetime.end.p0(ptr %17), !dbg !49358
  store ptr %191, ptr %17, align 8, !dbg !49358
  call void @llvm.lifetime.end.p0(ptr %17), !dbg !49358
  call void asm sideeffect "nop", ""(), !dbg !49359
  %192 = atomicrmw sub ptr %191, i64 1 release, align 8, !dbg !49360
  %193 = icmp eq i64 %192, 1, !dbg !49194
  br i1 %193, label %194, label %218, !dbg !49194

194:                                              ; preds = %187
  fence acquire, !dbg !49194
  %195 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %190), !dbg !49194
  %196 = load i64, ptr %181, align 8, !dbg !49194
  %197 = and i64 %196, -9223372036854775808, !dbg !49194
  %198 = icmp ne i64 %197, 0, !dbg !49194
  br i1 %198, label %199, label %200, !dbg !49194

199:                                              ; preds = %194
  br label %213, !dbg !49194

200:                                              ; preds = %194
  %201 = load i64, ptr %181, align 8, !dbg !49194
  %202 = and i64 %201, 4611686018427387904, !dbg !49194
  %203 = icmp ne i64 %202, 0, !dbg !49194
  %204 = xor i1 %203, true, !dbg !49194
  br i1 %204, label %205, label %208, !dbg !49194

205:                                              ; preds = %200
  %206 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 0, i32 1, !dbg !49194
  %207 = load i64, ptr %206, align 8, !dbg !49194
  br label %211, !dbg !49194

208:                                              ; preds = %200
  %209 = load i64, ptr %181, align 8, !dbg !49194
  %210 = shl i64 %209, 3, !dbg !49194
  br label %211, !dbg !49194

211:                                              ; preds = %205, %208
  %212 = phi i64 [ %210, %208 ], [ %207, %205 ], !dbg !49194
  br label %213, !dbg !49194

213:                                              ; preds = %199, %211
  %214 = phi i64 [ %212, %211 ], [ 23, %199 ], !dbg !49194
  %215 = add i64 %214, 8, !dbg !49194
  call void asm sideeffect "nop", ""(), !dbg !49194
  %216 = insertvalue { i64 } undef, i64 %215, 0, !dbg !49361
  %217 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %195, { i64 } %216), !dbg !49194
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %217), !dbg !49194
  br label %219, !dbg !49194

218:                                              ; preds = %187
  br label %219, !dbg !49194

219:                                              ; preds = %213, %218
  br label %221, !dbg !49194

220:                                              ; preds = %180
  br label %221, !dbg !49194

221:                                              ; preds = %219, %220
  %222 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 1, i32 0, !dbg !49194
  call void @"std::utils::variant::Variant::__deinit__()"(ptr %222), !dbg !49194
  call void @llvm.lifetime.end.p0(ptr %21), !dbg !49194
  call void @llvm.lifetime.end.p0(ptr %16), !dbg !49196
  call void @llvm.lifetime.start.p0(ptr %16), !dbg !49196
  %223 = getelementptr { ptr, i64, i64 }, ptr %16, i32 0, i32 1, !dbg !49196
  store i64 44, ptr %223, align 8, !dbg !49196
  %224 = getelementptr { ptr, i64, i64 }, ptr %16, i32 0, i32 0, !dbg !49196
  call void asm sideeffect "nop", ""(), !dbg !49196
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !49362
  store ptr @static_string_b95f74642d719c23, ptr %15, align 8, !dbg !49363
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !49362
  call void asm sideeffect "nop", ""(), !dbg !49196
  call void asm sideeffect "nop", ""(), !dbg !49364
  call void asm sideeffect "nop", ""(), !dbg !49197
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !49365
  store ptr @static_string_b95f74642d719c23, ptr %14, align 8, !dbg !49366
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !49365
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !49196
  store ptr @static_string_b95f74642d719c23, ptr %13, align 8, !dbg !49196
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !49196
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !49196
  store ptr @static_string_b95f74642d719c23, ptr %12, align 8, !dbg !49196
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !49196
  store ptr @static_string_b95f74642d719c23, ptr %224, align 8, !dbg !49196
  %225 = getelementptr { ptr, i64, i64 }, ptr %16, i32 0, i32 2, !dbg !49196
  store i64 2305843009213693952, ptr %225, align 8, !dbg !49196
  call void asm sideeffect "nop", ""(), !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49199
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !49367
  store ptr @static_string_a8d4ace0dc8d360e, ptr %11, align 8, !dbg !49368
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !49367
  call void asm sideeffect "nop", ""(), !dbg !49199
  call void asm sideeffect "nop", ""(), !dbg !49369
  call void asm sideeffect "nop", ""(), !dbg !49200
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !49370
  store ptr @static_string_a8d4ace0dc8d360e, ptr %10, align 8, !dbg !49371
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !49370
  call void asm sideeffect "nop", ""(), !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49201
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !49372
  store ptr @static_string_bbe01a6a523daf15, ptr %9, align 8, !dbg !49373
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !49372
  call void asm sideeffect "nop", ""(), !dbg !49201
  call void asm sideeffect "nop", ""(), !dbg !49374
  call void asm sideeffect "nop", ""(), !dbg !49202
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !49375
  store ptr @static_string_bbe01a6a523daf15, ptr %8, align 8, !dbg !49376
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !49375
  call void @"std::io::io::print()"(ptr %16, ptr %20, { ptr, i64 } { ptr @static_string_a8d4ace0dc8d360e, i64 1 }, { ptr, i64 } { ptr @static_string_bbe01a6a523daf15, i64 1 }, i1 false, { { i32 } } { { i32 } { i32 1 } }), !dbg !49198
  %226 = load i64, ptr %225, align 8, !dbg !49198
  %227 = and i64 %226, 4611686018427387904, !dbg !49198
  %228 = icmp ne i64 %227, 0, !dbg !49198
  br i1 %228, label %229, label %260, !dbg !49198

229:                                              ; preds = %221
  %230 = load ptr, ptr %224, align 8, !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49198
  %231 = getelementptr inbounds i8, ptr %230, i32 -8, !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49198
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !49377
  store ptr %231, ptr %7, align 8, !dbg !49378
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !49377
  call void asm sideeffect "nop", ""(), !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49379
  call void asm sideeffect "nop", ""(), !dbg !49203
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !49380
  store ptr %231, ptr %6, align 8, !dbg !49381
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !49380
  call void asm sideeffect "nop", ""(), !dbg !49198
  %232 = getelementptr { i64 }, ptr %231, i32 0, i32 0, !dbg !49382
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !49383
  store ptr %232, ptr %5, align 8, !dbg !49383
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !49383
  call void asm sideeffect "nop", ""(), !dbg !49384
  %233 = atomicrmw sub ptr %232, i64 1 release, align 8, !dbg !49385
  %234 = icmp eq i64 %233, 1, !dbg !49198
  br i1 %234, label %235, label %258, !dbg !49198

235:                                              ; preds = %229
  fence acquire, !dbg !49198
  %236 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %231), !dbg !49198
  %237 = load i64, ptr %225, align 8, !dbg !49198
  %238 = and i64 %237, -9223372036854775808, !dbg !49198
  %239 = icmp ne i64 %238, 0, !dbg !49198
  br i1 %239, label %240, label %241, !dbg !49198

240:                                              ; preds = %235
  br label %253, !dbg !49198

241:                                              ; preds = %235
  %242 = load i64, ptr %225, align 8, !dbg !49198
  %243 = and i64 %242, 4611686018427387904, !dbg !49198
  %244 = icmp ne i64 %243, 0, !dbg !49198
  %245 = xor i1 %244, true, !dbg !49198
  br i1 %245, label %246, label %248, !dbg !49198

246:                                              ; preds = %241
  %247 = load i64, ptr %223, align 8, !dbg !49198
  br label %251, !dbg !49198

248:                                              ; preds = %241
  %249 = load i64, ptr %225, align 8, !dbg !49198
  %250 = shl i64 %249, 3, !dbg !49198
  br label %251, !dbg !49198

251:                                              ; preds = %246, %248
  %252 = phi i64 [ %250, %248 ], [ %247, %246 ], !dbg !49198
  br label %253, !dbg !49198

253:                                              ; preds = %240, %251
  %254 = phi i64 [ %252, %251 ], [ 23, %240 ], !dbg !49198
  %255 = add i64 %254, 8, !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49198
  %256 = insertvalue { i64 } undef, i64 %255, 0, !dbg !49386
  %257 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %236, { i64 } %256), !dbg !49198
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %257), !dbg !49198
  br label %259, !dbg !49198

258:                                              ; preds = %229
  br label %259, !dbg !49198

259:                                              ; preds = %253, %258
  br label %261, !dbg !49198

260:                                              ; preds = %221
  br label %261, !dbg !49198

261:                                              ; preds = %259, %260
  call void @llvm.lifetime.end.p0(ptr %16), !dbg !49198
  %262 = getelementptr { ptr, i64, i64 }, ptr %20, i32 0, i32 2, !dbg !49198
  %263 = load i64, ptr %262, align 8, !dbg !49198
  %264 = and i64 %263, 4611686018427387904, !dbg !49198
  %265 = icmp ne i64 %264, 0, !dbg !49198
  br i1 %265, label %266, label %299, !dbg !49198

266:                                              ; preds = %261
  %267 = getelementptr { ptr, i64, i64 }, ptr %20, i32 0, i32 0, !dbg !49198
  %268 = load ptr, ptr %267, align 8, !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49198
  %269 = getelementptr inbounds i8, ptr %268, i32 -8, !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49198
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !49377
  store ptr %269, ptr %4, align 8, !dbg !49378
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !49377
  call void asm sideeffect "nop", ""(), !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49379
  call void asm sideeffect "nop", ""(), !dbg !49203
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !49380
  store ptr %269, ptr %3, align 8, !dbg !49381
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !49380
  call void asm sideeffect "nop", ""(), !dbg !49198
  %270 = getelementptr { i64 }, ptr %269, i32 0, i32 0, !dbg !49382
  call void @llvm.lifetime.end.p0(ptr %2), !dbg !49383
  store ptr %270, ptr %2, align 8, !dbg !49383
  call void @llvm.lifetime.end.p0(ptr %2), !dbg !49383
  call void asm sideeffect "nop", ""(), !dbg !49384
  %271 = atomicrmw sub ptr %270, i64 1 release, align 8, !dbg !49385
  %272 = icmp eq i64 %271, 1, !dbg !49198
  br i1 %272, label %273, label %297, !dbg !49198

273:                                              ; preds = %266
  fence acquire, !dbg !49198
  %274 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %269), !dbg !49198
  %275 = load i64, ptr %262, align 8, !dbg !49198
  %276 = and i64 %275, -9223372036854775808, !dbg !49198
  %277 = icmp ne i64 %276, 0, !dbg !49198
  br i1 %277, label %278, label %279, !dbg !49198

278:                                              ; preds = %273
  br label %292, !dbg !49198

279:                                              ; preds = %273
  %280 = load i64, ptr %262, align 8, !dbg !49198
  %281 = and i64 %280, 4611686018427387904, !dbg !49198
  %282 = icmp ne i64 %281, 0, !dbg !49198
  %283 = xor i1 %282, true, !dbg !49198
  br i1 %283, label %284, label %287, !dbg !49198

284:                                              ; preds = %279
  %285 = getelementptr { ptr, i64, i64 }, ptr %20, i32 0, i32 1, !dbg !49198
  %286 = load i64, ptr %285, align 8, !dbg !49198
  br label %290, !dbg !49198

287:                                              ; preds = %279
  %288 = load i64, ptr %262, align 8, !dbg !49198
  %289 = shl i64 %288, 3, !dbg !49198
  br label %290, !dbg !49198

290:                                              ; preds = %284, %287
  %291 = phi i64 [ %289, %287 ], [ %286, %284 ], !dbg !49198
  br label %292, !dbg !49198

292:                                              ; preds = %278, %290
  %293 = phi i64 [ %291, %290 ], [ 23, %278 ], !dbg !49198
  %294 = add i64 %293, 8, !dbg !49198
  call void asm sideeffect "nop", ""(), !dbg !49198
  %295 = insertvalue { i64 } undef, i64 %294, 0, !dbg !49386
  %296 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %274, { i64 } %295), !dbg !49198
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %296), !dbg !49198
  br label %298, !dbg !49198

297:                                              ; preds = %266
  br label %298, !dbg !49198

298:                                              ; preds = %292, %297
  br label %300, !dbg !49198

299:                                              ; preds = %261
  br label %300, !dbg !49198

300:                                              ; preds = %298, %299
  call void @llvm.lifetime.end.p0(ptr %20), !dbg !49198
  br label %301, !dbg !49387

301:                                              ; preds = %300, %179
  br label %302, !dbg !49388

302:                                              ; preds = %94, %301
  ret void, !dbg !49207
}

!1 = distinct !DICompileUnit(language: DW_LANG_Mojo, file: !1090, producer: "Mojo", isOptimized: false, runtimeVersion: 0, emissionKind: LineTablesOnly, nameTableKind: None)
!3 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1099)
!4 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1101)
!5 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1103)
!27 = distinct !DISubprogram(name: "__eq__", linkageName: "std::utils::_nicheable::NicheIndex::__eq__()", scope: !1141, file: !1141, line: 44, type: !1093, scopeLine: 44, spFlags: DISPFlagDefinition, unit: !1, annotations: !1151)
!56 = distinct !DISubprogram(name: "abort", linkageName: "std::os::os::abort()", scope: !1201, file: !1201, line: 327, type: !1093, scopeLine: 327, spFlags: DISPFlagDefinition, unit: !1, annotations: !1203)
!57 = distinct !DISubprogram(name: "_abort_impl", linkageName: "std::os::os::_abort_impl()", scope: !1201, file: !1201, line: 310, type: !1093, scopeLine: 310, spFlags: DISPFlagDefinition, unit: !1, annotations: !1205)
!58 = distinct !DISubprogram(name: "__init__", linkageName: "std::collections::string::string_span::StringSpan::__init__()", scope: !1206, file: !1206, line: 214, type: !1093, scopeLine: 214, spFlags: DISPFlagDefinition, unit: !1, annotations: !1208)
!59 = distinct !DISubprogram(name: "__init__", linkageName: "std::reflection::location::SourceLocation::__init__()", scope: !1209, file: !1209, line: 96, type: !1093, scopeLine: 96, spFlags: DISPFlagDefinition, unit: !1, annotations: !1211)
!60 = distinct !DISubprogram(name: "__init__", linkageName: "std::utils::variant::_NichedOptionalStorage::__init__()", scope: !1114, file: !1114, line: 241, type: !1093, scopeLine: 241, spFlags: DISPFlagDefinition, unit: !1, annotations: !1213)
!61 = distinct !DISubprogram(name: "isa", linkageName: "std::utils::variant::_NichedOptionalStorage::isa()", scope: !1114, file: !1114, line: 257, type: !1093, scopeLine: 257, spFlags: DISPFlagDefinition, unit: !1, annotations: !1215)
!62 = distinct !DISubprogram(name: "as_uninit", linkageName: "std::utils::variant::_DefaultNicheStorage::as_uninit()", scope: !1114, file: !1114, line: 127, type: !1093, scopeLine: 127, spFlags: DISPFlagDefinition, unit: !1, annotations: !1217)
!63 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1219)
!64 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1221)
!65 = distinct !DISubprogram(name: "classify_niche", linkageName: "std::builtin::tuple::Tuple::classify_niche()", scope: !1125, file: !1125, line: 350, type: !1093, scopeLine: 350, spFlags: DISPFlagDefinition, unit: !1, annotations: !1223)
!66 = distinct !DISubprogram(name: "_element_memory", linkageName: "std::builtin::tuple::Tuple::_element_memory()", scope: !1125, file: !1125, line: 291, type: !1093, scopeLine: 291, spFlags: DISPFlagDefinition, unit: !1, annotations: !1225)
!67 = distinct !DISubprogram(name: "unsafe_ptr", linkageName: "std::memory::maybe_uninit::MaybeUninit::unsafe_ptr()", scope: !1130, file: !1130, line: 414, type: !1093, scopeLine: 414, spFlags: DISPFlagDefinition, unit: !1, annotations: !1227)
!68 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1229)
!69 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1231)
!70 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1233)
!71 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1235)
!72 = distinct !DISubprogram(name: "classify_niche", linkageName: "std::utils::_nicheable::UnsafeSingleNicheable::classify_niche()", scope: !1141, file: !1141, line: 311, type: !1093, scopeLine: 311, spFlags: DISPFlagDefinition, unit: !1, annotations: !1237)
!73 = distinct !DISubprogram(name: "isa_niche", linkageName: "std::reflection::location::SourceLocation::isa_niche()", scope: !1209, file: !1209, line: 178, type: !1093, scopeLine: 178, spFlags: DISPFlagDefinition, unit: !1, annotations: !1239)
!74 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1241)
!75 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1243)
!76 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1245)
!77 = distinct !DILexicalBlock(scope: !60, file: !1114, line: 244, column: 13)
!78 = distinct !DISubprogram(name: "unsafe_ptr", linkageName: "std::utils::variant::_NichedOptionalStorage::unsafe_ptr()", scope: !1114, file: !1114, line: 267, type: !1093, scopeLine: 267, spFlags: DISPFlagDefinition, unit: !1, annotations: !1247)
!79 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1249)
!80 = distinct !DISubprogram(name: "__init__", linkageName: "std::utils::variant::_NichedOptionalStorage::__init__()", scope: !1114, file: !1114, line: 206, type: !1093, scopeLine: 206, spFlags: DISPFlagDefinition, unit: !1, annotations: !1251)
!81 = distinct !DILexicalBlock(scope: !80, file: !1114, line: 209, column: 13)
!82 = distinct !DISubprogram(name: "__init__", linkageName: "std::utils::variant::_DefaultNicheStorage::__init__()", scope: !1114, file: !1114, line: 120, type: !1093, scopeLine: 120, spFlags: DISPFlagDefinition, unit: !1, annotations: !1253)
!83 = distinct !DISubprogram(name: "as_uninit", linkageName: "std::utils::variant::_DefaultNicheStorage::as_uninit()", scope: !1114, file: !1114, line: 127, type: !1093, scopeLine: 127, spFlags: DISPFlagDefinition, unit: !1, annotations: !1255)
!84 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1257)
!85 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1259)
!86 = distinct !DISubprogram(name: "unsafe_write", linkageName: "std::memory::maybe_uninit::MaybeUninit::unsafe_write()", scope: !1130, file: !1130, line: 286, type: !1093, scopeLine: 286, spFlags: DISPFlagDefinition, unit: !1, annotations: !1261)
!87 = distinct !DISubprogram(name: "unsafe_ptr", linkageName: "std::memory::maybe_uninit::MaybeUninit::unsafe_ptr()", scope: !1130, file: !1130, line: 414, type: !1093, scopeLine: 414, spFlags: DISPFlagDefinition, unit: !1, annotations: !1263)
!88 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1265)
!89 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1267)
!90 = distinct !DISubprogram(name: "unsafe_write", linkageName: "std::memory::pointer::Pointer::unsafe_write()", scope: !1097, file: !1097, line: 2510, type: !1093, scopeLine: 2510, spFlags: DISPFlagDefinition, unit: !1, annotations: !1269)
!91 = distinct !DISubprogram(name: "unsafe_address_space_cast", linkageName: "std::memory::pointer::Pointer::unsafe_address_space_cast()", scope: !1097, file: !1097, line: 2315, type: !1093, scopeLine: 2315, spFlags: DISPFlagDefinition, unit: !1, annotations: !1271)
!92 = distinct !DILexicalBlock(scope: !60, file: !1114, line: 246, column: 13)
!93 = distinct !DISubprogram(name: "__init__", linkageName: "std::utils::variant::_NichedOptionalStorage::__init__()", scope: !1114, file: !1114, line: 198, type: !1093, scopeLine: 198, spFlags: DISPFlagDefinition, unit: !1, annotations: !1273)
!94 = distinct !DISubprogram(name: "write_niche", linkageName: "std::builtin::tuple::Tuple::write_niche()", scope: !1125, file: !1125, line: 326, type: !1093, scopeLine: 326, spFlags: DISPFlagDefinition, unit: !1, annotations: !1275)
!95 = distinct !DISubprogram(name: "_element_memory", linkageName: "std::builtin::tuple::Tuple::_element_memory()", scope: !1125, file: !1125, line: 291, type: !1093, scopeLine: 291, spFlags: DISPFlagDefinition, unit: !1, annotations: !1277)
!96 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1279)
!97 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1281)
!98 = distinct !DISubprogram(name: "write_niche", linkageName: "std::utils::_nicheable::UnsafeSingleNicheable::write_niche()", scope: !1141, file: !1141, line: 295, type: !1093, scopeLine: 295, spFlags: DISPFlagDefinition, unit: !1, annotations: !1283)
!99 = distinct !DISubprogram(name: "write_niche", linkageName: "std::reflection::location::SourceLocation::write_niche()", scope: !1209, file: !1209, line: 170, type: !1093, scopeLine: 170, spFlags: DISPFlagDefinition, unit: !1, annotations: !1285)
!100 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1287)
!101 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1289)
!102 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1291)
!103 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1293)
!104 = distinct !DISubprogram(name: "write", linkageName: "std::memory::pointer::Pointer::write()", scope: !1097, file: !1097, line: 2474, type: !1093, scopeLine: 2474, spFlags: DISPFlagDefinition, unit: !1, annotations: !1295)
!105 = distinct !DISubprogram(name: "unsafe_address_space_cast", linkageName: "std::memory::pointer::Pointer::unsafe_address_space_cast()", scope: !1097, file: !1097, line: 2315, type: !1093, scopeLine: 2315, spFlags: DISPFlagDefinition, unit: !1, annotations: !1297)
!106 = distinct !DILexicalBlock(scope: !57, file: !1201, line: 322, column: 9)
!107 = distinct !DISubprogram(name: "abort", linkageName: "std::os::os::abort()", scope: !1201, file: !1201, line: 234, type: !1093, scopeLine: 234, spFlags: DISPFlagDefinition, unit: !1, annotations: !1299)
!108 = distinct !DISubprogram(name: "_abort_base", linkageName: "std::os::os::_abort_base()", scope: !1201, file: !1201, line: 225, type: !1093, scopeLine: 225, spFlags: DISPFlagDefinition, unit: !1, annotations: !1301)
!109 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !1097, file: !1097, line: 2184, type: !1093, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !1303)
!110 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !1097, file: !1097, line: 539, type: !1093, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !1305)
!111 = distinct !DISubprogram(name: "fetch_sub", linkageName: "std::atomic::atomic::Atomic::fetch_sub()", scope: !1306, file: !1306, line: 497, type: !1093, scopeLine: 497, spFlags: DISPFlagDefinition, unit: !1, annotations: !1308)
!112 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::alloc::Layout::__init__()", scope: !1094, file: !1094, line: 1071, type: !1093, scopeLine: 1071, spFlags: DISPFlagDefinition, unit: !1, annotations: !1310)
!153 = distinct !DISubprogram(name: "__init__", linkageName: "std::collections::string::string_span::StringSpan::__init__()", scope: !1206, file: !1206, line: 226, type: !1093, scopeLine: 226, spFlags: DISPFlagDefinition, unit: !1, annotations: !1380)
!154 = distinct !DISubprogram(name: "__init__", linkageName: "std::collections::string::string_span::StringSpan::__init__()", scope: !1206, file: !1206, line: 226, type: !1093, scopeLine: 226, spFlags: DISPFlagDefinition, unit: !1, annotations: !1382)
!1044 = distinct !DISubprogram(name: "__bool__", linkageName: "std::collections::optional::Optional::__bool__()", scope: !1198, file: !1198, line: 498, type: !1093, scopeLine: 498, spFlags: DISPFlagDefinition, unit: !1, annotations: !3026)
!1090 = !DIFile(filename: "<unknown>", directory: "")
!1092 = !{null}
!1093 = !DISubroutineType(cc: DW_CC_normal, types: !1092)
!1094 = !DIFile(filename: "Mojo/stdlib/std/memory/alloc.mojo", directory: "")
!1097 = !DIFile(filename: "Mojo/stdlib/std/memory/pointer.mojo", directory: "")
!1098 = !{!"mojo_source_name", !"(shortened)"}
!1099 = !{!1098}
!1100 = !{!"mojo_source_name", !"(shortened)"}
!1101 = !{!1100}
!1102 = !{!"mojo_source_name", !"(shortened)"}
!1103 = !{!1102}
!1114 = !DIFile(filename: "Mojo/stdlib/std/utils/variant.mojo", directory: "")
!1125 = !DIFile(filename: "Mojo/stdlib/std/builtin/tuple.mojo", directory: "")
!1130 = !DIFile(filename: "Mojo/stdlib/std/memory/maybe_uninit.mojo", directory: "")
!1141 = !DIFile(filename: "Mojo/stdlib/std/utils/_nicheable.mojo", directory: "")
!1150 = !{!"mojo_source_name", !"(shortened)"}
!1151 = !{!1150}
!1198 = !DIFile(filename: "Mojo/stdlib/std/collections/optional.mojo", directory: "")
!1201 = !DIFile(filename: "Mojo/stdlib/std/os/os.mojo", directory: "")
!1202 = !{!"mojo_source_name", !"(shortened)"}
!1203 = !{!1202}
!1204 = !{!"mojo_source_name", !"(shortened)"}
!1205 = !{!1204}
!1206 = !DIFile(filename: "Mojo/stdlib/std/collections/string/string_span.mojo", directory: "")
!1207 = !{!"mojo_source_name", !"(shortened)"}
!1208 = !{!1207}
!1209 = !DIFile(filename: "Mojo/stdlib/std/reflection/location.mojo", directory: "")
!1210 = !{!"mojo_source_name", !"(shortened)"}
!1211 = !{!1210}
!1212 = !{!"mojo_source_name", !"(shortened)"}
!1213 = !{!1212}
!1214 = !{!"mojo_source_name", !"(shortened)"}
!1215 = !{!1214}
!1216 = !{!"mojo_source_name", !"(shortened)"}
!1217 = !{!1216}
!1218 = !{!"mojo_source_name", !"(shortened)"}
!1219 = !{!1218}
!1220 = !{!"mojo_source_name", !"(shortened)"}
!1221 = !{!1220}
!1222 = !{!"mojo_source_name", !"(shortened)"}
!1223 = !{!1222}
!1224 = !{!"mojo_source_name", !"(shortened)"}
!1225 = !{!1224}
!1226 = !{!"mojo_source_name", !"(shortened)"}
!1227 = !{!1226}
!1228 = !{!"mojo_source_name", !"(shortened)"}
!1229 = !{!1228}
!1230 = !{!"mojo_source_name", !"(shortened)"}
!1231 = !{!1230}
!1232 = !{!"mojo_source_name", !"(shortened)"}
!1233 = !{!1232}
!1234 = !{!"mojo_source_name", !"(shortened)"}
!1235 = !{!1234}
!1236 = !{!"mojo_source_name", !"(shortened)"}
!1237 = !{!1236}
!1238 = !{!"mojo_source_name", !"(shortened)"}
!1239 = !{!1238}
!1240 = !{!"mojo_source_name", !"(shortened)"}
!1241 = !{!1240}
!1242 = !{!"mojo_source_name", !"(shortened)"}
!1243 = !{!1242}
!1244 = !{!"mojo_source_name", !"(shortened)"}
!1245 = !{!1244}
!1246 = !{!"mojo_source_name", !"(shortened)"}
!1247 = !{!1246}
!1248 = !{!"mojo_source_name", !"(shortened)"}
!1249 = !{!1248}
!1250 = !{!"mojo_source_name", !"(shortened)"}
!1251 = !{!1250}
!1252 = !{!"mojo_source_name", !"(shortened)"}
!1253 = !{!1252}
!1254 = !{!"mojo_source_name", !"(shortened)"}
!1255 = !{!1254}
!1256 = !{!"mojo_source_name", !"(shortened)"}
!1257 = !{!1256}
!1258 = !{!"mojo_source_name", !"(shortened)"}
!1259 = !{!1258}
!1260 = !{!"mojo_source_name", !"(shortened)"}
!1261 = !{!1260}
!1262 = !{!"mojo_source_name", !"(shortened)"}
!1263 = !{!1262}
!1264 = !{!"mojo_source_name", !"(shortened)"}
!1265 = !{!1264}
!1266 = !{!"mojo_source_name", !"(shortened)"}
!1267 = !{!1266}
!1268 = !{!"mojo_source_name", !"(shortened)"}
!1269 = !{!1268}
!1270 = !{!"mojo_source_name", !"(shortened)"}
!1271 = !{!1270}
!1272 = !{!"mojo_source_name", !"(shortened)"}
!1273 = !{!1272}
!1274 = !{!"mojo_source_name", !"(shortened)"}
!1275 = !{!1274}
!1276 = !{!"mojo_source_name", !"(shortened)"}
!1277 = !{!1276}
!1278 = !{!"mojo_source_name", !"(shortened)"}
!1279 = !{!1278}
!1280 = !{!"mojo_source_name", !"(shortened)"}
!1281 = !{!1280}
!1282 = !{!"mojo_source_name", !"(shortened)"}
!1283 = !{!1282}
!1284 = !{!"mojo_source_name", !"(shortened)"}
!1285 = !{!1284}
!1286 = !{!"mojo_source_name", !"(shortened)"}
!1287 = !{!1286}
!1288 = !{!"mojo_source_name", !"(shortened)"}
!1289 = !{!1288}
!1290 = !{!"mojo_source_name", !"(shortened)"}
!1291 = !{!1290}
!1292 = !{!"mojo_source_name", !"(shortened)"}
!1293 = !{!1292}
!1294 = !{!"mojo_source_name", !"(shortened)"}
!1295 = !{!1294}
!1296 = !{!"mojo_source_name", !"(shortened)"}
!1297 = !{!1296}
!1298 = !{!"mojo_source_name", !"(shortened)"}
!1299 = !{!1298}
!1300 = !{!"mojo_source_name", !"(shortened)"}
!1301 = !{!1300}
!1302 = !{!"mojo_source_name", !"(shortened)"}
!1303 = !{!1302}
!1304 = !{!"mojo_source_name", !"(shortened)"}
!1305 = !{!1304}
!1306 = !DIFile(filename: "Mojo/stdlib/std/atomic/atomic.mojo", directory: "")
!1307 = !{!"mojo_source_name", !"(shortened)"}
!1308 = !{!1307}
!1309 = !{!"mojo_source_name", !"(shortened)"}
!1310 = !{!1309}
!1379 = !{!"mojo_source_name", !"(shortened)"}
!1380 = !{!1379}
!1381 = !{!"mojo_source_name", !"(shortened)"}
!1382 = !{!1381}
!3024 = !DIFile(filename: "buck-out/v2/art/cell/src/pkg/__pkg__/0123456789abcdef/src/pkg/w.mojo", directory: "")
!3025 = !{!"mojo_source_name", !"(shortened)"}
!3026 = !{!3025}
!49097 = distinct !DISubprogram(name: "_fire_idle_hook", linkageName: "pkg::w::Worker::_fire_idle_hook()", scope: !3024, file: !3024, line: 45, type: !1093, scopeLine: 45, spFlags: DISPFlagDefinition, unit: !1, annotations: !49108)
!49098 = distinct !DILexicalBlock(scope: !49097, file: !3024, line: 49, column: 13)
!49099 = distinct !DISubprogram(name: "value", linkageName: "std::collections::optional::Optional::value()", scope: !1198, file: !1198, line: 636, type: !1093, scopeLine: 636, spFlags: DISPFlagDefinition, unit: !1, annotations: !49111)
!49100 = distinct !DILexicalBlock(scope: !49099, file: !1198, line: 656, column: 13)
!49101 = distinct !DISubprogram(name: "_unsafe_unchecked_value", linkageName: "std::collections::optional::Optional::_unsafe_unchecked_value()", scope: !1198, file: !1198, line: 669, type: !1093, scopeLine: 669, spFlags: DISPFlagDefinition, unit: !1, annotations: !49185)
!49102 = distinct !DISubprogram(name: "_unsafe_element_ptr", linkageName: "std::collections::optional::Optional::_unsafe_element_ptr()", scope: !1198, file: !1198, line: 677, type: !1093, scopeLine: 677, spFlags: DISPFlagDefinition, unit: !1, annotations: !49188)
!49103 = distinct !DILexicalBlock(scope: !49097, file: !3024, line: 54, column: 13)
!49104 = distinct !DILexicalBlock(scope: !49103, file: !3024, line: 55, column: 17)
!49105 = distinct !DISubprogram(name: "fire", linkageName: "pkg::w::ErasedHook::fire()", scope: !49190, file: !49190, line: 32, type: !1093, scopeLine: 32, spFlags: DISPFlagDefinition, unit: !1, annotations: !49192)
!49106 = distinct !DILexicalBlock(scope: !49103, file: !3024, line: 59, column: 17)
!49107 = !{!"mojo_source_name", !"(shortened)"}
!49108 = !{!49107}
!49109 = !DILocation(line: 48, column: 12, scope: !49097)
!49110 = !{!"mojo_source_name", !"(shortened)"}
!49111 = !{!49110}
!49112 = !DILocation(line: 50, column: 41, scope: !49097)
!49113 = !DILocation(line: 655, column: 29, scope: !49099, inlinedAt: !49112)
!49114 = !DILocation(line: 663, column: 39, scope: !49100, inlinedAt: !49112)
!49115 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !49114)
!49116 = !DILocation(line: 657, column: 17, scope: !49100, inlinedAt: !49112)
!49117 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !49116)
!49118 = !DILocation(line: 656, column: 18, scope: !49100, inlinedAt: !49112)
!49119 = !DILocation(line: 339, column: 31, scope: !56, inlinedAt: !49118)
!49120 = !DILocation(line: 317, column: 61, scope: !57, inlinedAt: !49119)
!49121 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !49120)
!49122 = !DILocation(line: 317, column: 15, scope: !57, inlinedAt: !49119)
!49123 = !DILocation(line: 243, column: 28, scope: !60, inlinedAt: !49122)
!49124 = !DILocation(line: 259, column: 73, scope: !61, inlinedAt: !49123)
!49125 = !DILocation(line: 133, column: 44, scope: !62, inlinedAt: !49124)
!49126 = !DILocation(line: 2205, column: 16, scope: !63, inlinedAt: !49125)
!49127 = !DILocation(line: 259, column: 42, scope: !61, inlinedAt: !49123)
!49128 = !DILocation(line: 367, column: 38, scope: !65, inlinedAt: !49127)
!49129 = !DILocation(line: 297, column: 43, scope: !66, inlinedAt: !49128)
!49130 = !DILocation(line: 433, column: 36, scope: !67, inlinedAt: !49129)
!49131 = !DILocation(line: 2205, column: 16, scope: !68, inlinedAt: !49130)
!49132 = !DILocation(line: 300, column: 14, scope: !66, inlinedAt: !49128)
!49133 = !DILocation(line: 2205, column: 16, scope: !70, inlinedAt: !49132)
!49134 = !DILocation(line: 366, column: 70, scope: !65, inlinedAt: !49127)
!49135 = !DILocation(line: 323, column: 47, scope: !72, inlinedAt: !49134)
!49136 = !DILocation(line: 180, column: 40, scope: !73, inlinedAt: !49135)
!49137 = !DILocation(line: 2205, column: 16, scope: !74, inlinedAt: !49136)
!49138 = !DILocation(line: 181, column: 27, scope: !73, inlinedAt: !49135)
!49139 = !DILocation(line: 182, column: 33, scope: !73, inlinedAt: !49135)
!49140 = !DILocation(line: 2205, column: 16, scope: !75, inlinedAt: !49139)
!49141 = !DILocation(line: 260, column: 29, scope: !61, inlinedAt: !49123)
!49142 = !DILocation(line: 244, column: 48, scope: !77, inlinedAt: !49122)
!49143 = !DILocation(line: 273, column: 43, scope: !78, inlinedAt: !49142)
!49144 = !DILocation(line: 133, column: 44, scope: !62, inlinedAt: !49143)
!49145 = !DILocation(line: 2205, column: 16, scope: !63, inlinedAt: !49144)
!49146 = !DILocation(line: 274, column: 31, scope: !78, inlinedAt: !49142)
!49147 = !DILocation(line: 2205, column: 16, scope: !79, inlinedAt: !49146)
!49148 = !DILocation(line: 244, column: 24, scope: !77, inlinedAt: !49122)
!49149 = !DILocation(line: 209, column: 28, scope: !81, inlinedAt: !49148)
!49150 = !DILocation(line: 210, column: 38, scope: !81, inlinedAt: !49148)
!49151 = !DILocation(line: 133, column: 44, scope: !83, inlinedAt: !49150)
!49152 = !DILocation(line: 2205, column: 16, scope: !84, inlinedAt: !49151)
!49153 = !DILocation(line: 210, column: 55, scope: !81, inlinedAt: !49148)
!49154 = !DILocation(line: 308, column: 24, scope: !86, inlinedAt: !49153)
!49155 = !DILocation(line: 433, column: 36, scope: !87, inlinedAt: !49154)
!49156 = !DILocation(line: 2205, column: 16, scope: !88, inlinedAt: !49155)
!49157 = !DILocation(line: 308, column: 39, scope: !86, inlinedAt: !49153)
!49158 = !DILocation(line: 2551, column: 53, scope: !90, inlinedAt: !49157)
!49159 = !DILocation(line: 2336, column: 16, scope: !91, inlinedAt: !49158)
!49160 = !DILocation(line: 246, column: 24, scope: !92, inlinedAt: !49122)
!49161 = !DILocation(line: 202, column: 24, scope: !93, inlinedAt: !49160)
!49162 = !DILocation(line: 203, column: 67, scope: !93, inlinedAt: !49160)
!49163 = !DILocation(line: 133, column: 44, scope: !83, inlinedAt: !49162)
!49164 = !DILocation(line: 2205, column: 16, scope: !84, inlinedAt: !49163)
!49165 = !DILocation(line: 203, column: 36, scope: !93, inlinedAt: !49160)
!49166 = !DILocation(line: 344, column: 38, scope: !94, inlinedAt: !49165)
!49167 = !DILocation(line: 297, column: 43, scope: !95, inlinedAt: !49166)
!49168 = !DILocation(line: 433, column: 36, scope: !87, inlinedAt: !49167)
!49169 = !DILocation(line: 2205, column: 16, scope: !88, inlinedAt: !49168)
!49170 = !DILocation(line: 300, column: 14, scope: !95, inlinedAt: !49166)
!49171 = !DILocation(line: 2205, column: 16, scope: !96, inlinedAt: !49170)
!49172 = !DILocation(line: 343, column: 67, scope: !94, inlinedAt: !49165)
!49173 = !DILocation(line: 306, column: 25, scope: !98, inlinedAt: !49172)
!49174 = !DILocation(line: 171, column: 36, scope: !99, inlinedAt: !49173)
!49175 = !DILocation(line: 2205, column: 16, scope: !100, inlinedAt: !49174)
!49176 = !DILocation(line: 171, column: 52, scope: !99, inlinedAt: !49173)
!49177 = !DILocation(line: 173, column: 30, scope: !99, inlinedAt: !49173)
!49178 = !DILocation(line: 2205, column: 16, scope: !102, inlinedAt: !49177)
!49179 = !DILocation(line: 173, column: 38, scope: !99, inlinedAt: !49173)
!49180 = !DILocation(line: 2506, column: 53, scope: !104, inlinedAt: !49179)
!49181 = !DILocation(line: 2336, column: 16, scope: !105, inlinedAt: !49180)
!49182 = !DILocation(line: 323, column: 10, scope: !57, inlinedAt: !49119)
!49183 = !DILocation(line: 245, column: 16, scope: !107, inlinedAt: !49182)
!49184 = !{!"mojo_source_name", !"(shortened)"}
!49185 = !{!49184}
!49186 = !DILocation(line: 666, column: 44, scope: !49099, inlinedAt: !49112)
!49187 = !{!"mojo_source_name", !"(shortened)"}
!49188 = !{!49187}
!49189 = !DILocation(line: 672, column: 40, scope: !49101, inlinedAt: !49186)
!49190 = !DIFile(filename: "buck-out/v2/art/cell/src/pkg/__pkg__/0123456789abcdef/src/pkg/w.mojo", directory: "")
!49191 = !{!"mojo_source_name", !"(shortened)"}
!49192 = !{!49191}
!49193 = !DILocation(line: 55, column: 26, scope: !49104)
!49194 = !DILocation(line: 59, column: 77, scope: !49106)
!49195 = !DILocation(line: 2205, column: 16, scope: !109, inlinedAt: !49194)
!49196 = !DILocation(line: 59, column: 23, scope: !49106)
!49197 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !49196)
!49198 = !DILocation(line: 59, column: 22, scope: !49106)
!49199 = !DILocation(line: 232, column: 35, scope: !153, inlinedAt: !49198)
!49200 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !49199)
!49201 = !DILocation(line: 232, column: 35, scope: !154, inlinedAt: !49198)
!49202 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !49201)
!49203 = !DILocation(line: 2205, column: 16, scope: !109, inlinedAt: !49198)
!49204 = !DILocation(line: 0, scope: !49097)
!49205 = !DILocation(line: 504, column: 24, scope: !1044, inlinedAt: !49109)
!49206 = !DILocation(line: 504, column: 46, scope: !1044, inlinedAt: !49109)
!49207 = !DILocation(line: 48, column: 9, scope: !49097)
!49208 = !DILocation(line: 49, column: 13, scope: !49098)
!49209 = !DILocation(line: 504, column: 46, scope: !1044, inlinedAt: !49113)
!49210 = !DILocation(line: 655, column: 9, scope: !49099, inlinedAt: !49112)
!49211 = !DILocation(line: 539, column: 9, scope: !3, inlinedAt: !49114)
!49212 = !DILocation(line: 547, column: 10, scope: !3, inlinedAt: !49114)
!49213 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !49114)
!49214 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49115)
!49215 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49115)
!49216 = !DILocation(line: 222, column: 23, scope: !58, inlinedAt: !49114)
!49217 = !DILocation(line: 96, column: 9, scope: !59, inlinedAt: !49114)
!49218 = !DILocation(line: 539, column: 9, scope: !3, inlinedAt: !49116)
!49219 = !DILocation(line: 547, column: 10, scope: !3, inlinedAt: !49116)
!49220 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !49116)
!49221 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49117)
!49222 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49117)
!49223 = !DILocation(line: 315, column: 5, scope: !57, inlinedAt: !49119)
!49224 = !DILocation(line: 539, column: 9, scope: !3, inlinedAt: !49120)
!49225 = !DILocation(line: 547, column: 10, scope: !3, inlinedAt: !49120)
!49226 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !49120)
!49227 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49121)
!49228 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49121)
!49229 = !DILocation(line: 222, column: 23, scope: !58, inlinedAt: !49120)
!49230 = !DILocation(line: 96, column: 9, scope: !59, inlinedAt: !49120)
!49231 = !DILocation(line: 241, column: 31, scope: !60, inlinedAt: !49122)
!49232 = !DILocation(line: 257, column: 25, scope: !61, inlinedAt: !49123)
!49233 = !DILocation(line: 258, column: 23, scope: !61, inlinedAt: !49123)
!49234 = !DILocation(line: 132, column: 28, scope: !62, inlinedAt: !49124)
!49235 = !DILocation(line: 132, column: 20, scope: !62, inlinedAt: !49124)
!49236 = !DILocation(line: 2210, column: 37, scope: !63, inlinedAt: !49125)
!49237 = !DILocation(line: 539, column: 9, scope: !64, inlinedAt: !49126)
!49238 = !DILocation(line: 547, column: 10, scope: !64, inlinedAt: !49126)
!49239 = !DILocation(line: 134, column: 49, scope: !62, inlinedAt: !49124)
!49240 = !DILocation(line: 431, column: 28, scope: !67, inlinedAt: !49129)
!49241 = !DILocation(line: 431, column: 20, scope: !67, inlinedAt: !49129)
!49242 = !DILocation(line: 432, column: 49, scope: !67, inlinedAt: !49129)
!49243 = !DILocation(line: 2210, column: 37, scope: !68, inlinedAt: !49130)
!49244 = !DILocation(line: 539, column: 9, scope: !69, inlinedAt: !49131)
!49245 = !DILocation(line: 547, column: 10, scope: !69, inlinedAt: !49131)
!49246 = !DILocation(line: 297, column: 47, scope: !66, inlinedAt: !49128)
!49247 = !DILocation(line: 297, column: 20, scope: !66, inlinedAt: !49128)
!49248 = !DILocation(line: 2210, column: 37, scope: !70, inlinedAt: !49132)
!49249 = !DILocation(line: 539, column: 9, scope: !71, inlinedAt: !49133)
!49250 = !DILocation(line: 547, column: 10, scope: !71, inlinedAt: !49133)
!49251 = !DILocation(line: 301, column: 40, scope: !66, inlinedAt: !49128)
!49252 = !DILocation(line: 2210, column: 37, scope: !74, inlinedAt: !49136)
!49253 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49137)
!49254 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49137)
!49255 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49138)
!49256 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49138)
!49257 = !DILocation(line: 2210, column: 37, scope: !75, inlinedAt: !49139)
!49258 = !DILocation(line: 539, column: 9, scope: !76, inlinedAt: !49140)
!49259 = !DILocation(line: 547, column: 10, scope: !76, inlinedAt: !49140)
!49260 = !DILocation(line: 182, column: 35, scope: !73, inlinedAt: !49135)
!49261 = !DILocation(line: 183, column: 13, scope: !73, inlinedAt: !49135)
!49262 = !DILocation(line: 323, column: 30, scope: !72, inlinedAt: !49134)
!49263 = !DILocation(line: 323, column: 26, scope: !72, inlinedAt: !49134)
!49264 = !DILocation(line: 53, column: 20, scope: !27, inlinedAt: !49141)
!49265 = !DILocation(line: 53, column: 28, scope: !27, inlinedAt: !49141)
!49266 = !DILocation(line: 243, column: 9, scope: !60, inlinedAt: !49122)
!49267 = !DILocation(line: 268, column: 23, scope: !78, inlinedAt: !49142)
!49268 = !DILocation(line: 132, column: 28, scope: !62, inlinedAt: !49143)
!49269 = !DILocation(line: 132, column: 20, scope: !62, inlinedAt: !49143)
!49270 = !DILocation(line: 2210, column: 37, scope: !63, inlinedAt: !49144)
!49271 = !DILocation(line: 539, column: 9, scope: !64, inlinedAt: !49145)
!49272 = !DILocation(line: 547, column: 10, scope: !64, inlinedAt: !49145)
!49273 = !DILocation(line: 134, column: 49, scope: !62, inlinedAt: !49143)
!49274 = !DILocation(line: 2210, column: 37, scope: !79, inlinedAt: !49146)
!49275 = !DILocation(line: 539, column: 9, scope: !69, inlinedAt: !49147)
!49276 = !DILocation(line: 547, column: 10, scope: !69, inlinedAt: !49147)
!49277 = !DILocation(line: 275, column: 49, scope: !78, inlinedAt: !49142)
!49278 = !DILocation(line: 244, column: 57, scope: !77, inlinedAt: !49122)
!49279 = !DILocation(line: 206, column: 34, scope: !80, inlinedAt: !49148)
!49280 = !DILocation(line: 207, column: 23, scope: !80, inlinedAt: !49148)
!49281 = !DILocation(line: 121, column: 24, scope: !82, inlinedAt: !49149)
!49282 = !DILocation(line: 132, column: 28, scope: !83, inlinedAt: !49150)
!49283 = !DILocation(line: 132, column: 20, scope: !83, inlinedAt: !49150)
!49284 = !DILocation(line: 2210, column: 37, scope: !84, inlinedAt: !49151)
!49285 = !DILocation(line: 539, column: 9, scope: !85, inlinedAt: !49152)
!49286 = !DILocation(line: 547, column: 10, scope: !85, inlinedAt: !49152)
!49287 = !DILocation(line: 134, column: 49, scope: !83, inlinedAt: !49150)
!49288 = !DILocation(line: 431, column: 28, scope: !87, inlinedAt: !49154)
!49289 = !DILocation(line: 431, column: 20, scope: !87, inlinedAt: !49154)
!49290 = !DILocation(line: 432, column: 49, scope: !87, inlinedAt: !49154)
!49291 = !DILocation(line: 2210, column: 37, scope: !88, inlinedAt: !49155)
!49292 = !DILocation(line: 539, column: 9, scope: !89, inlinedAt: !49156)
!49293 = !DILocation(line: 547, column: 10, scope: !89, inlinedAt: !49156)
!49294 = !DILocation(line: 2341, column: 37, scope: !91, inlinedAt: !49158)
!49295 = !DILocation(line: 539, column: 9, scope: !89, inlinedAt: !49159)
!49296 = !DILocation(line: 547, column: 10, scope: !89, inlinedAt: !49159)
!49297 = !DILocation(line: 2551, column: 73, scope: !90, inlinedAt: !49157)
!49298 = !DILocation(line: 2552, column: 19, scope: !90, inlinedAt: !49157)
!49299 = !DILocation(line: 206, column: 9, scope: !80, inlinedAt: !49148)
!49300 = !DILocation(line: 198, column: 22, scope: !93, inlinedAt: !49160)
!49301 = !DILocation(line: 121, column: 24, scope: !82, inlinedAt: !49161)
!49302 = !DILocation(line: 132, column: 28, scope: !83, inlinedAt: !49162)
!49303 = !DILocation(line: 132, column: 20, scope: !83, inlinedAt: !49162)
!49304 = !DILocation(line: 2210, column: 37, scope: !84, inlinedAt: !49163)
!49305 = !DILocation(line: 539, column: 9, scope: !85, inlinedAt: !49164)
!49306 = !DILocation(line: 547, column: 10, scope: !85, inlinedAt: !49164)
!49307 = !DILocation(line: 134, column: 49, scope: !83, inlinedAt: !49162)
!49308 = !DILocation(line: 431, column: 28, scope: !87, inlinedAt: !49167)
!49309 = !DILocation(line: 431, column: 20, scope: !87, inlinedAt: !49167)
!49310 = !DILocation(line: 432, column: 49, scope: !87, inlinedAt: !49167)
!49311 = !DILocation(line: 2210, column: 37, scope: !88, inlinedAt: !49168)
!49312 = !DILocation(line: 539, column: 9, scope: !89, inlinedAt: !49169)
!49313 = !DILocation(line: 547, column: 10, scope: !89, inlinedAt: !49169)
!49314 = !DILocation(line: 297, column: 47, scope: !95, inlinedAt: !49166)
!49315 = !DILocation(line: 297, column: 20, scope: !95, inlinedAt: !49166)
!49316 = !DILocation(line: 2210, column: 37, scope: !96, inlinedAt: !49170)
!49317 = !DILocation(line: 539, column: 9, scope: !97, inlinedAt: !49171)
!49318 = !DILocation(line: 547, column: 10, scope: !97, inlinedAt: !49171)
!49319 = !DILocation(line: 301, column: 40, scope: !95, inlinedAt: !49166)
!49320 = !DILocation(line: 2210, column: 37, scope: !100, inlinedAt: !49174)
!49321 = !DILocation(line: 539, column: 9, scope: !101, inlinedAt: !49175)
!49322 = !DILocation(line: 547, column: 10, scope: !101, inlinedAt: !49175)
!49323 = !DILocation(line: 539, column: 9, scope: !101, inlinedAt: !49176)
!49324 = !DILocation(line: 547, column: 10, scope: !101, inlinedAt: !49176)
!49325 = !DILocation(line: 2210, column: 37, scope: !102, inlinedAt: !49177)
!49326 = !DILocation(line: 539, column: 9, scope: !103, inlinedAt: !49178)
!49327 = !DILocation(line: 547, column: 10, scope: !103, inlinedAt: !49178)
!49328 = !DILocation(line: 2341, column: 37, scope: !105, inlinedAt: !49180)
!49329 = !DILocation(line: 539, column: 9, scope: !103, inlinedAt: !49181)
!49330 = !DILocation(line: 547, column: 10, scope: !103, inlinedAt: !49181)
!49331 = !DILocation(line: 2506, column: 73, scope: !104, inlinedAt: !49179)
!49332 = !DILocation(line: 2507, column: 19, scope: !104, inlinedAt: !49179)
!49333 = !DILocation(line: 198, column: 9, scope: !93, inlinedAt: !49160)
!49334 = !DILocation(line: 317, column: 31, scope: !57, inlinedAt: !49119)
!49335 = !DILocation(line: 322, column: 37, scope: !106, inlinedAt: !49119)
!49336 = !DILocation(line: 241, column: 27, scope: !107, inlinedAt: !49182)
!49337 = !DILocation(line: 226, column: 31, scope: !108, inlinedAt: !49183)
!49338 = !DILocation(line: 229, column: 5, scope: !108, inlinedAt: !49183)
!49339 = !DILocation(line: 682, column: 65, scope: !49102, inlinedAt: !49189)
!49340 = !DILocation(line: 682, column: 69, scope: !49102, inlinedAt: !49189)
!49341 = !DILocation(line: 682, column: 23, scope: !49102, inlinedAt: !49189)
!49342 = !DILocation(line: 674, column: 10, scope: !49101, inlinedAt: !49186)
!49343 = !DILocation(line: 50, column: 13, scope: !49097)
!49344 = !DILocation(line: 51, column: 23, scope: !49097)
!49345 = !DILocation(line: 53, column: 9, scope: !49097)
!49346 = !DILocation(line: 53, column: 21, scope: !49097)
!49347 = !DILocation(line: 56, column: 20, scope: !49103)
!49348 = !DILocation(line: 34, column: 13, scope: !49105, inlinedAt: !49193)
!49349 = !DILocation(line: 34, column: 26, scope: !49105, inlinedAt: !49193)
!49350 = !DILocation(line: 34, column: 21, scope: !49105, inlinedAt: !49193)
!49351 = !DILocation(line: 61, column: 27, scope: !49103)
!49352 = !DILocation(line: 539, column: 9, scope: !101, inlinedAt: !49194)
!49353 = !DILocation(line: 547, column: 10, scope: !101, inlinedAt: !49194)
!49354 = !DILocation(line: 2210, column: 37, scope: !109, inlinedAt: !49194)
!49355 = !DILocation(line: 539, column: 9, scope: !110, inlinedAt: !49195)
!49356 = !DILocation(line: 547, column: 10, scope: !110, inlinedAt: !49195)
!49357 = !DILocation(line: 525, column: 41, scope: !111, inlinedAt: !49194)
!49358 = !DILocation(line: 525, column: 33, scope: !111, inlinedAt: !49194)
!49359 = !DILocation(line: 531, column: 39, scope: !111, inlinedAt: !49194)
!49360 = !DILocation(line: 531, column: 10, scope: !111, inlinedAt: !49194)
!49361 = !DILocation(line: 1071, column: 9, scope: !112, inlinedAt: !49194)
!49362 = !DILocation(line: 539, column: 9, scope: !3, inlinedAt: !49196)
!49363 = !DILocation(line: 547, column: 10, scope: !3, inlinedAt: !49196)
!49364 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !49196)
!49365 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49197)
!49366 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49197)
!49367 = !DILocation(line: 539, column: 9, scope: !3, inlinedAt: !49199)
!49368 = !DILocation(line: 547, column: 10, scope: !3, inlinedAt: !49199)
!49369 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !49199)
!49370 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49200)
!49371 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49200)
!49372 = !DILocation(line: 539, column: 9, scope: !3, inlinedAt: !49201)
!49373 = !DILocation(line: 547, column: 10, scope: !3, inlinedAt: !49201)
!49374 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !49201)
!49375 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !49202)
!49376 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !49202)
!49377 = !DILocation(line: 539, column: 9, scope: !101, inlinedAt: !49198)
!49378 = !DILocation(line: 547, column: 10, scope: !101, inlinedAt: !49198)
!49379 = !DILocation(line: 2210, column: 37, scope: !109, inlinedAt: !49198)
!49380 = !DILocation(line: 539, column: 9, scope: !110, inlinedAt: !49203)
!49381 = !DILocation(line: 547, column: 10, scope: !110, inlinedAt: !49203)
!49382 = !DILocation(line: 525, column: 41, scope: !111, inlinedAt: !49198)
!49383 = !DILocation(line: 525, column: 33, scope: !111, inlinedAt: !49198)
!49384 = !DILocation(line: 531, column: 39, scope: !111, inlinedAt: !49198)
!49385 = !DILocation(line: 531, column: 10, scope: !111, inlinedAt: !49198)
!49386 = !DILocation(line: 1071, column: 9, scope: !112, inlinedAt: !49198)
!49387 = !DILocation(line: 60, column: 17, scope: !49106)
!49388 = !DILocation(line: 45, column: 9, scope: !49097)
!131469 = !{!"function_entry_count", i64 0}
