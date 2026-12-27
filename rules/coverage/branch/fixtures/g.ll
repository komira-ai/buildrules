; *** IR Dump After PGOInstrumentationUse on [module] ***

define internal ptr @"test_g::_entry_hammer()"(ptr noundef %0) #1 !dbg !45548 !prof !67789 {
  %2 = alloca ptr, i64 1, align 8, !dbg !45596
  %3 = alloca ptr, i64 1, align 8, !dbg !45596
  %4 = alloca ptr, i64 1, align 8, !dbg !45596
  %5 = alloca ptr, i64 1, align 8, !dbg !45596
  %6 = alloca ptr, i64 1, align 8, !dbg !45596
  %7 = alloca ptr, i64 1, align 8, !dbg !45596
  %8 = alloca ptr, i64 1, align 8, !dbg !45596
  %9 = alloca ptr, i64 1, align 8, !dbg !45596
  %10 = alloca ptr, i64 1, align 8, !dbg !45596
  %11 = alloca ptr, i64 1, align 8, !dbg !45596
  %12 = alloca ptr, i64 1, align 8, !dbg !45596
  %13 = alloca { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, i64 1, align 8, !dbg !45596
  %14 = alloca ptr, i64 1, align 8, !dbg !45596
  %15 = alloca ptr, i64 1, align 8, !dbg !45596
  %16 = alloca ptr, i64 1, align 8, !dbg !45596
  %17 = alloca ptr, i64 1, align 8, !dbg !45596
  %18 = alloca ptr, i64 1, align 8, !dbg !45596
  %19 = alloca ptr, i64 1, align 8, !dbg !45596
  %20 = alloca ptr, i64 1, align 8, !dbg !45596
  %21 = alloca { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, i64 1, align 8, !dbg !45596
  %22 = alloca { i64 }, i64 1, align 8, !dbg !45596
  %23 = alloca { i64 }, i64 1, align 8, !dbg !45596
  call void asm sideeffect "nop", ""(), !dbg !45563
  call void asm sideeffect "nop", ""(), !dbg !45597
  call void asm sideeffect "nop", ""(), !dbg !45563
  br label %24, !dbg !45598

24:                                               ; preds = %173, %1
  %25 = phi i64 [ 0, %1 ], [ %35, %173 ], !dbg !45598
  call void asm sideeffect "nop", ""(), !dbg !45564
  %26 = icmp eq i64 %25, 50000, !dbg !45599
  br i1 %26, label %27, label %28, !dbg !45600, !prof !67897

27:                                               ; preds = %24
  call void @"std::builtin::error::__mojo_debugger_raise_hook()"(), !dbg !45601
  br label %33, !dbg !45602

28:                                               ; preds = %24
  %29 = add i64 %25, 1, !dbg !45603
  call void @llvm.lifetime.start.p0(ptr %23), !dbg !45604
  store i64 %25, ptr %23, align 8, !dbg !45604
  %30 = load { i64 }, ptr %23, align 8, !dbg !45604
  %31 = insertvalue { { i64 }, i8 } undef, { i64 } %30, 0, !dbg !45604
  %32 = insertvalue { { i64 }, i8 } %31, i8 1, 1, !dbg !45604
  call void @llvm.lifetime.end.p0(ptr %23), !dbg !45604
  br label %33, !dbg !45604

33:                                               ; preds = %27, %28
  %34 = phi { { i64 }, i8 } [ %32, %28 ], [ zeroinitializer, %27 ], !dbg !45600
  %35 = phi i64 [ %29, %28 ], [ %25, %27 ], !dbg !45600
  %36 = extractvalue { { i64 }, i8 } %34, 1, !dbg !45564
  %37 = icmp eq i8 %36, 0, !dbg !45564
  br i1 %37, label %38, label %39, !dbg !45564, !prof !67897

38:                                               ; preds = %33
  br label %42, !dbg !45564

39:                                               ; preds = %33
  %40 = extractvalue { { i64 }, i8 } %34, 0, !dbg !45564
  call void @llvm.lifetime.start.p0(ptr %22), !dbg !45564
  store { i64 } %40, ptr %22, align 8, !dbg !45564
  %41 = load i64, ptr %22, align 8, !dbg !45564
  call void @llvm.lifetime.end.p0(ptr %22), !dbg !45564
  br label %42, !dbg !45564

42:                                               ; preds = %38, %39
  %43 = phi i64 [ %41, %39 ], [ undef, %38 ], !dbg !45564
  br i1 %37, label %44, label %46, !dbg !45564, !prof !67897

44:                                               ; preds = %42
  %45 = tail call ptr @"test_g::_null_ptr()"(), !dbg !45605
  ret ptr %45, !dbg !45606

46:                                               ; preds = %42
  call void asm sideeffect "nop", ""(), !dbg !45567
  call void asm sideeffect "nop", ""(), !dbg !45570
  call void @llvm.lifetime.end.p0(ptr %21), !dbg !45573
  call void @llvm.lifetime.start.p0(ptr %21), !dbg !45573
  call void asm sideeffect "nop", ""(), !dbg !45573
  call void asm sideeffect "nop", ""(), !dbg !45607
  %47 = call { i1, ptr } @"std::ffi::__init__::_Global::get_or_create_ptr()"(ptr %21), !dbg !45608
  %48 = extractvalue { i1, ptr } %47, 0, !dbg !45608
  %49 = extractvalue { i1, ptr } %47, 1, !dbg !45608
  br i1 %48, label %50, label %51, !dbg !45608, !prof !67896

50:                                               ; preds = %46
  br label %55, !dbg !45608

51:                                               ; preds = %46
  %52 = call ptr @"std::memory::owned_pointer::OwnedPointer::__getitem__()"(ptr %49), !dbg !45609
  call void @llvm.lifetime.end.p0(ptr %20), !dbg !45610
  store ptr %52, ptr %20, align 8, !dbg !45610
  call void @llvm.lifetime.end.p0(ptr %20), !dbg !45610
  call void asm sideeffect "nop", ""(), !dbg !45574
  call void asm sideeffect "nop", ""(), !dbg !45574
  call void @llvm.lifetime.end.p0(ptr %19), !dbg !45611
  store ptr %52, ptr %19, align 8, !dbg !45612
  call void @llvm.lifetime.end.p0(ptr %19), !dbg !45611
  call void asm sideeffect "nop", ""(), !dbg !45575
  %53 = getelementptr { i64 }, ptr %52, i32 0, i32 0, !dbg !45613
  call void @llvm.lifetime.end.p0(ptr %18), !dbg !45614
  store ptr %53, ptr %18, align 8, !dbg !45614
  call void @llvm.lifetime.end.p0(ptr %18), !dbg !45614
  call void asm sideeffect "nop", ""(), !dbg !45576
  call void asm sideeffect "nop", ""(), !dbg !45615
  call void asm sideeffect "nop", ""(), !dbg !45577
  call void @llvm.lifetime.end.p0(ptr %17), !dbg !45616
  store ptr %53, ptr %17, align 8, !dbg !45617
  call void @llvm.lifetime.end.p0(ptr %17), !dbg !45616
  call void asm sideeffect "nop", ""(), !dbg !45576
  %54 = atomicrmw add ptr %53, i64 1 monotonic, align 8, !dbg !45576
  br label %55, !dbg !45618

55:                                               ; preds = %50, %51
  br i1 %48, label %56, label %97, !dbg !45573, !prof !67896

56:                                               ; preds = %55
  %57 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 0, i32 2, !dbg !45573
  %58 = load i64, ptr %57, align 8, !dbg !45573
  %59 = and i64 %58, 4611686018427387904, !dbg !45573
  %60 = icmp ne i64 %59, 0, !dbg !45573
  br i1 %60, label %61, label %94, !dbg !45573

61:                                               ; preds = %56
  %62 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 0, i32 0, !dbg !45573
  %63 = load ptr, ptr %62, align 8, !dbg !45573
  call void asm sideeffect "nop", ""(), !dbg !45573
  %64 = getelementptr inbounds i8, ptr %63, i32 -8, !dbg !45573
  call void asm sideeffect "nop", ""(), !dbg !45573
  call void @llvm.lifetime.end.p0(ptr %16), !dbg !45619
  store ptr %64, ptr %16, align 8, !dbg !45620
  call void @llvm.lifetime.end.p0(ptr %16), !dbg !45619
  call void asm sideeffect "nop", ""(), !dbg !45573
  call void asm sideeffect "nop", ""(), !dbg !45621
  call void asm sideeffect "nop", ""(), !dbg !45578
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !45622
  store ptr %64, ptr %15, align 8, !dbg !45623
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !45622
  call void asm sideeffect "nop", ""(), !dbg !45573
  %65 = getelementptr { i64 }, ptr %64, i32 0, i32 0, !dbg !45624
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !45625
  store ptr %65, ptr %14, align 8, !dbg !45625
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !45625
  call void asm sideeffect "nop", ""(), !dbg !45626
  %66 = atomicrmw sub ptr %65, i64 1 release, align 8, !dbg !45627
  %67 = icmp eq i64 %66, 1, !dbg !45573
  br i1 %67, label %68, label %92, !dbg !45573

68:                                               ; preds = %61
  fence acquire, !dbg !45573
  %69 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %64), !dbg !45573
  %70 = load i64, ptr %57, align 8, !dbg !45573
  %71 = and i64 %70, -9223372036854775808, !dbg !45573
  %72 = icmp ne i64 %71, 0, !dbg !45573
  br i1 %72, label %73, label %74, !dbg !45573

73:                                               ; preds = %68
  br label %87, !dbg !45573

74:                                               ; preds = %68
  %75 = load i64, ptr %57, align 8, !dbg !45573
  %76 = and i64 %75, 4611686018427387904, !dbg !45573
  %77 = icmp ne i64 %76, 0, !dbg !45573
  %78 = xor i1 %77, true, !dbg !45573
  br i1 %78, label %79, label %82, !dbg !45573

79:                                               ; preds = %74
  %80 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 0, i32 1, !dbg !45573
  %81 = load i64, ptr %80, align 8, !dbg !45573
  br label %85, !dbg !45573

82:                                               ; preds = %74
  %83 = load i64, ptr %57, align 8, !dbg !45573
  %84 = shl i64 %83, 3, !dbg !45573
  br label %85, !dbg !45573

85:                                               ; preds = %79, %82
  %86 = phi i64 [ %84, %82 ], [ %81, %79 ], !dbg !45573
  br label %87, !dbg !45573

87:                                               ; preds = %73, %85
  %88 = phi i64 [ %86, %85 ], [ 23, %73 ], !dbg !45573
  %89 = add i64 %88, 8, !dbg !45573
  call void asm sideeffect "nop", ""(), !dbg !45573
  %90 = insertvalue { i64 } undef, i64 %89, 0, !dbg !45628
  %91 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %69, { i64 } %90), !dbg !45573
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %91), !dbg !45573
  br label %93, !dbg !45573

92:                                               ; preds = %61
  br label %93, !dbg !45573

93:                                               ; preds = %87, %92
  br label %95, !dbg !45573

94:                                               ; preds = %56
  br label %95, !dbg !45573

95:                                               ; preds = %93, %94
  %96 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %21, i32 0, i32 1, i32 0, !dbg !45573
  call void @"std::utils::variant::Variant::__deinit__()"(ptr %96), !dbg !45573
  call void @llvm.lifetime.end.p0(ptr %21), !dbg !45573
  br label %98, !dbg !45629

97:                                               ; preds = %55
  call void @llvm.lifetime.end.p0(ptr %21), !dbg !45573
  br label %98, !dbg !45630

98:                                               ; preds = %95, %97
  %99 = sdiv i64 %43, 2, !dbg !45631
  %100 = mul i64 %99, 2, !dbg !45631
  %101 = sub i64 %43, %100, !dbg !45631
  %102 = icmp slt i64 %43, 0, !dbg !45631
  %103 = icmp ne i64 %101, 0, !dbg !45631
  %104 = and i1 %102, %103, !dbg !45631
  %105 = select i1 %104, i64 2, i64 0, !dbg !45631, !prof !67896
  %106 = add i64 %101, %105, !dbg !45631
  call void asm sideeffect "nop", ""(), !dbg !45581
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !45584
  call void @llvm.lifetime.start.p0(ptr %13), !dbg !45584
  call void asm sideeffect "nop", ""(), !dbg !45584
  call void asm sideeffect "nop", ""(), !dbg !45587
  %107 = icmp slt i64 %106, 0, !dbg !45632
  %108 = icmp sge i64 %106, 2, !dbg !45633
  %109 = select i1 %107, i1 true, i1 %108, !dbg !45634, !prof !67896
  br i1 %109, label %110, label %115, !dbg !45635, !prof !67896

110:                                              ; preds = %98
  call void asm sideeffect "nop", ""(), !dbg !45588
  %111 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 0, i32 1, !dbg !45589
  store i64 37, ptr %111, align 8, !dbg !45589
  %112 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 0, i32 0, !dbg !45589
  call void asm sideeffect "nop", ""(), !dbg !45589
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !45636
  store ptr @static_string_d625165b098e7a0b, ptr %12, align 8, !dbg !45637
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !45636
  call void asm sideeffect "nop", ""(), !dbg !45589
  call void asm sideeffect "nop", ""(), !dbg !45638
  call void asm sideeffect "nop", ""(), !dbg !45590
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !45639
  store ptr @static_string_d625165b098e7a0b, ptr %11, align 8, !dbg !45640
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !45639
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !45589
  store ptr @static_string_d625165b098e7a0b, ptr %10, align 8, !dbg !45589
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !45589
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !45589
  store ptr @static_string_d625165b098e7a0b, ptr %9, align 8, !dbg !45589
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !45589
  store ptr @static_string_d625165b098e7a0b, ptr %112, align 8, !dbg !45589
  %113 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 0, i32 2, !dbg !45589
  store i64 2305843009213693952, ptr %113, align 8, !dbg !45589
  %114 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 1, !dbg !45641
  call void @"std::builtin::error::StackTrace::collect_if_enabled()"(i64 0, ptr %114), !dbg !45642
  call void @"std::builtin::error::__mojo_debugger_raise_hook()"(), !dbg !45588
  br label %116, !dbg !45643

115:                                              ; preds = %98
  br label %116, !dbg !45644

116:                                              ; preds = %110, %115
  br i1 %109, label %117, label %118, !dbg !45587, !prof !67896

117:                                              ; preds = %116
  br label %129, !dbg !45587

118:                                              ; preds = %116
  %119 = call { i1, ptr } @"std::ffi::__init__::_Global::get_or_create_ptr()"(ptr %13), !dbg !45645
  %120 = extractvalue { i1, ptr } %119, 0, !dbg !45645
  %121 = extractvalue { i1, ptr } %119, 1, !dbg !45645
  br i1 %120, label %122, label %123, !dbg !45645, !prof !67896

122:                                              ; preds = %118
  br label %128, !dbg !45645

123:                                              ; preds = %118
  %124 = call ptr @"std::memory::owned_pointer::OwnedPointer::__getitem__()"(ptr %121), !dbg !45646
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !45647
  store ptr %124, ptr %8, align 8, !dbg !45647
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !45647
  call void asm sideeffect "nop", ""(), !dbg !45591
  %125 = getelementptr inbounds { i64 }, ptr %124, i64 %106, !dbg !45591
  call void asm sideeffect "nop", ""(), !dbg !45591
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !45648
  store ptr %125, ptr %7, align 8, !dbg !45649
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !45648
  call void asm sideeffect "nop", ""(), !dbg !45592
  %126 = getelementptr { i64 }, ptr %125, i32 0, i32 0, !dbg !45650
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !45651
  store ptr %126, ptr %6, align 8, !dbg !45651
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !45651
  call void asm sideeffect "nop", ""(), !dbg !45593
  call void asm sideeffect "nop", ""(), !dbg !45652
  call void asm sideeffect "nop", ""(), !dbg !45594
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !45653
  store ptr %126, ptr %5, align 8, !dbg !45654
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !45653
  call void asm sideeffect "nop", ""(), !dbg !45593
  %127 = atomicrmw add ptr %126, i64 2 monotonic, align 8, !dbg !45593
  br label %128, !dbg !45655

128:                                              ; preds = %122, %123
  br label %129, !dbg !45645

129:                                              ; preds = %117, %128
  %130 = phi i1 [ %120, %128 ], [ true, %117 ], !dbg !45587
  br i1 %130, label %131, label %172, !dbg !45584, !prof !67896

131:                                              ; preds = %129
  %132 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 0, i32 2, !dbg !45584
  %133 = load i64, ptr %132, align 8, !dbg !45584
  %134 = and i64 %133, 4611686018427387904, !dbg !45584
  %135 = icmp ne i64 %134, 0, !dbg !45584
  br i1 %135, label %136, label %169, !dbg !45584

136:                                              ; preds = %131
  %137 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 0, i32 0, !dbg !45584
  %138 = load ptr, ptr %137, align 8, !dbg !45584
  call void asm sideeffect "nop", ""(), !dbg !45584
  %139 = getelementptr inbounds i8, ptr %138, i32 -8, !dbg !45584
  call void asm sideeffect "nop", ""(), !dbg !45584
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !45656
  store ptr %139, ptr %4, align 8, !dbg !45657
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !45656
  call void asm sideeffect "nop", ""(), !dbg !45584
  call void asm sideeffect "nop", ""(), !dbg !45658
  call void asm sideeffect "nop", ""(), !dbg !45595
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !45659
  store ptr %139, ptr %3, align 8, !dbg !45660
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !45659
  call void asm sideeffect "nop", ""(), !dbg !45584
  %140 = getelementptr { i64 }, ptr %139, i32 0, i32 0, !dbg !45661
  call void @llvm.lifetime.end.p0(ptr %2), !dbg !45662
  store ptr %140, ptr %2, align 8, !dbg !45662
  call void @llvm.lifetime.end.p0(ptr %2), !dbg !45662
  call void asm sideeffect "nop", ""(), !dbg !45663
  %141 = atomicrmw sub ptr %140, i64 1 release, align 8, !dbg !45664
  %142 = icmp eq i64 %141, 1, !dbg !45584
  br i1 %142, label %143, label %167, !dbg !45584

143:                                              ; preds = %136
  fence acquire, !dbg !45584
  %144 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %139), !dbg !45584
  %145 = load i64, ptr %132, align 8, !dbg !45584
  %146 = and i64 %145, -9223372036854775808, !dbg !45584
  %147 = icmp ne i64 %146, 0, !dbg !45584
  br i1 %147, label %148, label %149, !dbg !45584

148:                                              ; preds = %143
  br label %162, !dbg !45584

149:                                              ; preds = %143
  %150 = load i64, ptr %132, align 8, !dbg !45584
  %151 = and i64 %150, 4611686018427387904, !dbg !45584
  %152 = icmp ne i64 %151, 0, !dbg !45584
  %153 = xor i1 %152, true, !dbg !45584
  br i1 %153, label %154, label %157, !dbg !45584

154:                                              ; preds = %149
  %155 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 0, i32 1, !dbg !45584
  %156 = load i64, ptr %155, align 8, !dbg !45584
  br label %160, !dbg !45584

157:                                              ; preds = %149
  %158 = load i64, ptr %132, align 8, !dbg !45584
  %159 = shl i64 %158, 3, !dbg !45584
  br label %160, !dbg !45584

160:                                              ; preds = %154, %157
  %161 = phi i64 [ %159, %157 ], [ %156, %154 ], !dbg !45584
  br label %162, !dbg !45584

162:                                              ; preds = %148, %160
  %163 = phi i64 [ %161, %160 ], [ 23, %148 ], !dbg !45584
  %164 = add i64 %163, 8, !dbg !45584
  call void asm sideeffect "nop", ""(), !dbg !45584
  %165 = insertvalue { i64 } undef, i64 %164, 0, !dbg !45665
  %166 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %144, { i64 } %165), !dbg !45584
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %166), !dbg !45584
  br label %168, !dbg !45584

167:                                              ; preds = %136
  br label %168, !dbg !45584

168:                                              ; preds = %162, %167
  br label %170, !dbg !45584

169:                                              ; preds = %131
  br label %170, !dbg !45584

170:                                              ; preds = %168, %169
  %171 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %13, i32 0, i32 1, i32 0, !dbg !45584
  call void @"std::utils::variant::Variant::__deinit__()"(ptr %171), !dbg !45584
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !45584
  br label %173, !dbg !45666

172:                                              ; preds = %129
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !45584
  br label %173, !dbg !45667

173:                                              ; preds = %170, %172
  br label %24, !dbg !45598
}
!0 = distinct !DICompileUnit(language: DW_LANG_Mojo, file: !813, producer: "Mojo", isOptimized: false, runtimeVersion: 0, emissionKind: LineTablesOnly, nameTableKind: None)
!1 = distinct !DICompileUnit(language: DW_LANG_Mojo, file: !814, producer: "Mojo", isOptimized: false, runtimeVersion: 0, emissionKind: LineTablesOnly, nameTableKind: None)
!2 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !819, file: !819, line: 539, type: !817, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !821)
!3 = distinct !DISubprogram(name: "fetch_add", linkageName: "std::atomic::atomic::Atomic::fetch_add()", scope: !822, file: !822, line: 452, type: !817, scopeLine: 452, spFlags: DISPFlagDefinition, unit: !1, annotations: !824)
!4 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !819, file: !819, line: 2184, type: !817, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !826)
!5 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !819, file: !819, line: 539, type: !817, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !828)
!11 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !819, file: !819, line: 539, type: !817, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !839)
!12 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !819, file: !819, line: 2184, type: !817, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !841)
!13 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !819, file: !819, line: 539, type: !817, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !843)
!58 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !819, file: !819, line: 539, type: !817, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !933)
!63 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !819, file: !819, line: 2184, type: !817, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !943)
!64 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !819, file: !819, line: 539, type: !817, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !945)
!65 = distinct !DISubprogram(name: "fetch_sub", linkageName: "std::atomic::atomic::Atomic::fetch_sub()", scope: !822, file: !822, line: 497, type: !817, scopeLine: 497, spFlags: DISPFlagDefinition, unit: !1, annotations: !947)
!66 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::alloc::Layout::__init__()", scope: !948, file: !948, line: 1071, type: !817, scopeLine: 1071, spFlags: DISPFlagDefinition, unit: !1, annotations: !950)
!67 = distinct !DISubprogram(name: "range", linkageName: "std::builtin::range::range()", scope: !951, file: !951, line: 612, type: !817, scopeLine: 612, spFlags: DISPFlagDefinition, unit: !1, annotations: !953)
!68 = distinct !DISubprogram(name: "__next__", linkageName: "std::builtin::range::_ZeroStartingRange::__next__()", scope: !951, file: !951, line: 61, type: !817, scopeLine: 61, spFlags: DISPFlagDefinition, unit: !1, annotations: !955)
!69 = distinct !DILexicalBlock(scope: !68, file: !951, line: 64, column: 13)
!72 = distinct !DISubprogram(name: "__init__", linkageName: "std::builtin::error::Error::__init__()", scope: !958, file: !958, line: 179, type: !817, scopeLine: 179, spFlags: DISPFlagDefinition, unit: !1, annotations: !960)
!813 = !DIFile(filename: "tests/test_g.mojo", directory: "")
!814 = !DIFile(filename: "<unknown>", directory: "")
!816 = !{null}
!817 = !DISubroutineType(cc: DW_CC_normal, types: !816)
!818 = !DIFile(filename: "buck-out/v2/art/cell/src/pkg/__pkg__/0123456789abcdef/src/pkg/g.mojo", directory: "")
!819 = !DIFile(filename: "Mojo/stdlib/std/memory/pointer.mojo", directory: "")
!820 = !{!"mojo_source_name", !"(shortened)"}
!821 = !{!820}
!822 = !DIFile(filename: "Mojo/stdlib/std/atomic/atomic.mojo", directory: "")
!823 = !{!"mojo_source_name", !"(shortened)"}
!824 = !{!823}
!825 = !{!"mojo_source_name", !"(shortened)"}
!826 = !{!825}
!827 = !{!"mojo_source_name", !"(shortened)"}
!828 = !{!827}
!838 = !{!"mojo_source_name", !"(shortened)"}
!839 = !{!838}
!840 = !{!"mojo_source_name", !"(shortened)"}
!841 = !{!840}
!842 = !{!"mojo_source_name", !"(shortened)"}
!843 = !{!842}
!932 = !{!"mojo_source_name", !"(shortened)"}
!933 = !{!932}
!942 = !{!"mojo_source_name", !"(shortened)"}
!943 = !{!942}
!944 = !{!"mojo_source_name", !"(shortened)"}
!945 = !{!944}
!946 = !{!"mojo_source_name", !"(shortened)"}
!947 = !{!946}
!948 = !DIFile(filename: "Mojo/stdlib/std/memory/alloc.mojo", directory: "")
!949 = !{!"mojo_source_name", !"(shortened)"}
!950 = !{!949}
!951 = !DIFile(filename: "Mojo/stdlib/std/builtin/range.mojo", directory: "")
!952 = !{!"mojo_source_name", !"(shortened)"}
!953 = !{!952}
!954 = !{!"mojo_source_name", !"(shortened)"}
!955 = !{!954}
!958 = !DIFile(filename: "Mojo/stdlib/std/builtin/error.mojo", directory: "")
!959 = !{!"mojo_source_name", !"(shortened)"}
!960 = !{!959}
!45548 = distinct !DISubprogram(name: "_entry_hammer", linkageName: "test_g::_entry_hammer()", scope: !813, file: !813, line: 159, type: !817, scopeLine: 159, spFlags: DISPFlagDefinition, unit: !0, annotations: !45562)
!45549 = distinct !DILexicalBlock(scope: !45548, file: !813, line: 172, column: 9)
!45550 = distinct !DISubprogram(name: "try_incr", linkageName: "pkg::g::GlobalCounter::try_incr()", scope: !818, file: !818, line: 183, type: !817, scopeLine: 183, spFlags: DISPFlagDefinition, unit: !1, annotations: !45566)
!45551 = distinct !DISubprogram(name: "try_add", linkageName: "pkg::g::GlobalCounterTable::try_add()", scope: !818, file: !818, line: 113, type: !817, scopeLine: 113, spFlags: DISPFlagDefinition, unit: !1, annotations: !45569)
!45552 = distinct !DILexicalBlock(scope: !45551, file: !818, line: 116, column: 13)
!45553 = distinct !DISubprogram(name: "add", linkageName: "pkg::g::GlobalCounterTable::add()", scope: !818, file: !818, line: 91, type: !817, scopeLine: 91, spFlags: DISPFlagDefinition, unit: !1, annotations: !45572)
!45554 = distinct !DILexicalBlock(scope: !45551, file: !818, line: 118, column: 13)
!45555 = distinct !DISubprogram(name: "try_add", linkageName: "pkg::g::GlobalCounterTable::try_add()", scope: !818, file: !818, line: 113, type: !817, scopeLine: 113, spFlags: DISPFlagDefinition, unit: !1, annotations: !45580)
!45556 = distinct !DILexicalBlock(scope: !45555, file: !818, line: 116, column: 13)
!45557 = distinct !DISubprogram(name: "add", linkageName: "pkg::g::GlobalCounterTable::add()", scope: !818, file: !818, line: 91, type: !817, scopeLine: 91, spFlags: DISPFlagDefinition, unit: !1, annotations: !45583)
!45558 = distinct !DISubprogram(name: "_check", linkageName: "pkg::g::GlobalCounterTable::_check()", scope: !818, file: !818, line: 85, type: !817, scopeLine: 85, spFlags: DISPFlagDefinition, unit: !1, annotations: !45586)
!45559 = distinct !DILexicalBlock(scope: !45558, file: !818, line: 87, column: 13)
!45560 = distinct !DILexicalBlock(scope: !45555, file: !818, line: 118, column: 13)
!45561 = !{!"mojo_source_name", !"(shortened)"}
!45562 = !{!45561}
!45563 = !DILocation(line: 171, column: 19, scope: !45548)
!45564 = !DILocation(line: 171, column: 19, scope: !45549)
!45565 = !{!"mojo_source_name", !"(shortened)"}
!45566 = !{!45565}
!45567 = !DILocation(line: 172, column: 19, scope: !45549)
!45568 = !{!"mojo_source_name", !"(shortened)"}
!45569 = !{!45568}
!45570 = !DILocation(line: 185, column: 24, scope: !45550, inlinedAt: !45567)
!45571 = !{!"mojo_source_name", !"(shortened)"}
!45572 = !{!45571}
!45573 = !DILocation(line: 116, column: 21, scope: !45552, inlinedAt: !45570)
!45574 = !DILocation(line: 101, column: 19, scope: !45553, inlinedAt: !45573)
!45575 = !DILocation(line: 101, column: 65, scope: !45553, inlinedAt: !45573)
!45576 = !DILocation(line: 475, column: 58, scope: !3, inlinedAt: !45575)
!45577 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !45576)
!45578 = !DILocation(line: 2205, column: 16, scope: !63, inlinedAt: !45573)
!45579 = !{!"mojo_source_name", !"(shortened)"}
!45580 = !{!45579}
!45581 = !DILocation(line: 173, column: 18, scope: !45549)
!45582 = !{!"mojo_source_name", !"(shortened)"}
!45583 = !{!45582}
!45584 = !DILocation(line: 116, column: 21, scope: !45556, inlinedAt: !45581)
!45585 = !{!"mojo_source_name", !"(shortened)"}
!45586 = !{!45585}
!45587 = !DILocation(line: 93, column: 20, scope: !45557, inlinedAt: !45584)
!45588 = !DILocation(line: 87, column: 24, scope: !45559, inlinedAt: !45587)
!45589 = !DILocation(line: 185, column: 29, scope: !72, inlinedAt: !45588)
!45590 = !DILocation(line: 2205, column: 16, scope: !12, inlinedAt: !45589)
!45591 = !DILocation(line: 101, column: 19, scope: !45557, inlinedAt: !45584)
!45592 = !DILocation(line: 101, column: 65, scope: !45557, inlinedAt: !45584)
!45593 = !DILocation(line: 475, column: 58, scope: !3, inlinedAt: !45592)
!45594 = !DILocation(line: 2205, column: 16, scope: !4, inlinedAt: !45593)
!45595 = !DILocation(line: 2205, column: 16, scope: !63, inlinedAt: !45584)
!45596 = !DILocation(line: 0, scope: !45548)
!45597 = !DILocation(line: 647, column: 37, scope: !67, inlinedAt: !45563)
!45598 = !DILocation(line: 171, column: 5, scope: !45548)
!45599 = !DILocation(line: 63, column: 17, scope: !68, inlinedAt: !45564)
!45600 = !DILocation(line: 63, column: 9, scope: !68, inlinedAt: !45564)
!45601 = !DILocation(line: 64, column: 32, scope: !69, inlinedAt: !45564)
!45602 = !DILocation(line: 64, column: 13, scope: !69, inlinedAt: !45564)
!45603 = !DILocation(line: 65, column: 26, scope: !68, inlinedAt: !45564)
!45604 = !DILocation(line: 66, column: 9, scope: !68, inlinedAt: !45564)
!45605 = !DILocation(line: 174, column: 51, scope: !45548)
!45606 = !DILocation(line: 174, column: 5, scope: !45548)
!45607 = !DILocation(line: 93, column: 20, scope: !45553, inlinedAt: !45573)
!45608 = !DILocation(line: 94, column: 43, scope: !45553, inlinedAt: !45573)
!45609 = !DILocation(line: 100, column: 35, scope: !45553, inlinedAt: !45573)
!45610 = !DILocation(line: 100, column: 27, scope: !45553, inlinedAt: !45573)
!45611 = !DILocation(line: 539, column: 9, scope: !2, inlinedAt: !45574)
!45612 = !DILocation(line: 547, column: 10, scope: !2, inlinedAt: !45574)
!45613 = !DILocation(line: 474, column: 41, scope: !3, inlinedAt: !45575)
!45614 = !DILocation(line: 474, column: 33, scope: !3, inlinedAt: !45575)
!45615 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !45576)
!45616 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !45577)
!45617 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !45577)
!45618 = !DILocation(line: 91, column: 9, scope: !45553, inlinedAt: !45573)
!45619 = !DILocation(line: 539, column: 9, scope: !58, inlinedAt: !45573)
!45620 = !DILocation(line: 547, column: 10, scope: !58, inlinedAt: !45573)
!45621 = !DILocation(line: 2210, column: 37, scope: !63, inlinedAt: !45573)
!45622 = !DILocation(line: 539, column: 9, scope: !64, inlinedAt: !45578)
!45623 = !DILocation(line: 547, column: 10, scope: !64, inlinedAt: !45578)
!45624 = !DILocation(line: 525, column: 41, scope: !65, inlinedAt: !45573)
!45625 = !DILocation(line: 525, column: 33, scope: !65, inlinedAt: !45573)
!45626 = !DILocation(line: 531, column: 39, scope: !65, inlinedAt: !45573)
!45627 = !DILocation(line: 531, column: 10, scope: !65, inlinedAt: !45573)
!45628 = !DILocation(line: 1071, column: 9, scope: !66, inlinedAt: !45573)
!45629 = !DILocation(line: 120, column: 5, scope: !45554, inlinedAt: !45570)
!45630 = !DILocation(line: 120, column: 5, scope: !45551, inlinedAt: !45570)
!45631 = !DILocation(line: 173, column: 21, scope: !45549)
!45632 = !DILocation(line: 86, column: 17, scope: !45558, inlinedAt: !45587)
!45633 = !DILocation(line: 86, column: 29, scope: !45558, inlinedAt: !45587)
!45634 = !DILocation(line: 86, column: 21, scope: !45558, inlinedAt: !45587)
!45635 = !DILocation(line: 86, column: 9, scope: !45558, inlinedAt: !45587)
!45636 = !DILocation(line: 539, column: 9, scope: !11, inlinedAt: !45589)
!45637 = !DILocation(line: 547, column: 10, scope: !11, inlinedAt: !45589)
!45638 = !DILocation(line: 2210, column: 37, scope: !12, inlinedAt: !45589)
!45639 = !DILocation(line: 539, column: 9, scope: !13, inlinedAt: !45590)
!45640 = !DILocation(line: 547, column: 10, scope: !13, inlinedAt: !45590)
!45641 = !DILocation(line: 186, column: 13, scope: !72, inlinedAt: !45588)
!45642 = !DILocation(line: 186, column: 58, scope: !72, inlinedAt: !45588)
!45643 = !DILocation(line: 87, column: 13, scope: !45559, inlinedAt: !45587)
!45644 = !DILocation(line: 85, column: 9, scope: !45558, inlinedAt: !45587)
!45645 = !DILocation(line: 94, column: 43, scope: !45557, inlinedAt: !45584)
!45646 = !DILocation(line: 100, column: 35, scope: !45557, inlinedAt: !45584)
!45647 = !DILocation(line: 100, column: 27, scope: !45557, inlinedAt: !45584)
!45648 = !DILocation(line: 539, column: 9, scope: !2, inlinedAt: !45591)
!45649 = !DILocation(line: 547, column: 10, scope: !2, inlinedAt: !45591)
!45650 = !DILocation(line: 474, column: 41, scope: !3, inlinedAt: !45592)
!45651 = !DILocation(line: 474, column: 33, scope: !3, inlinedAt: !45592)
!45652 = !DILocation(line: 2210, column: 37, scope: !4, inlinedAt: !45593)
!45653 = !DILocation(line: 539, column: 9, scope: !5, inlinedAt: !45594)
!45654 = !DILocation(line: 547, column: 10, scope: !5, inlinedAt: !45594)
!45655 = !DILocation(line: 91, column: 9, scope: !45557, inlinedAt: !45584)
!45656 = !DILocation(line: 539, column: 9, scope: !58, inlinedAt: !45584)
!45657 = !DILocation(line: 547, column: 10, scope: !58, inlinedAt: !45584)
!45658 = !DILocation(line: 2210, column: 37, scope: !63, inlinedAt: !45584)
!45659 = !DILocation(line: 539, column: 9, scope: !64, inlinedAt: !45595)
!45660 = !DILocation(line: 547, column: 10, scope: !64, inlinedAt: !45595)
!45661 = !DILocation(line: 525, column: 41, scope: !65, inlinedAt: !45584)
!45662 = !DILocation(line: 525, column: 33, scope: !65, inlinedAt: !45584)
!45663 = !DILocation(line: 531, column: 39, scope: !65, inlinedAt: !45584)
!45664 = !DILocation(line: 531, column: 10, scope: !65, inlinedAt: !45584)
!45665 = !DILocation(line: 1071, column: 9, scope: !66, inlinedAt: !45584)
!45666 = !DILocation(line: 120, column: 5, scope: !45560, inlinedAt: !45581)
!45667 = !DILocation(line: 120, column: 5, scope: !45555, inlinedAt: !45581)
!67789 = !{!"function_entry_count", i64 8}
!67896 = !{!"branch_weights", i32 0, i32 400000}
!67897 = !{!"branch_weights", i32 8, i32 400000}
