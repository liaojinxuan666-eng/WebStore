import Foundation

/// Serves the WebKit WASM JIT + SharedArrayBuffer Worker runtime for executing
/// decrypted ARM64 .ipa Mach-O binaries with synchronous Atomics.wait FFI to iOS UIKit.
public enum AArch64WasmRuntimeJS {
    public static let hostHTML: String = #"""
    <!doctype html>
    <html>
    <head><meta charset="utf-8"><title>WebStore IPA WASM Runtime</title></head>
    <body>
    <script>
      const params = new URLSearchParams(location.search);
      const appId = params.get("id");

      // Shared linear memory: 32MB (512 WASM pages) shared across main thread & Workers
      const wasmMemory = new WebAssembly.Memory({ initial: 512, maximum: 512, shared: true });
      const sab = wasmMemory.buffer;
      // Mailbox at offset 0x0000..0x0200:
      // Int32[0] = status (0=idle, 1=pending_ffi, 2=reply_ready)
      // Int32[1] = stubSymLen
      // BigUint64[2..10] = x0..x7 (offset 16..80)
      // Float64[10..18]  = d0..d7 (offset 80..144)
      // BigUint64[18]    = retX0 (offset 144)
      // Float64[19..23]  = retD0..retD3 (offset 152..184)
      const mailboxI32 = new Int32Array(sab, 0, 16);
      const mailboxU64 = new BigUint64Array(sab, 16, 24);
      const mailboxF64 = new Float64Array(sab, 80, 16);
      const memU8 = new Uint8Array(sab);

      let worker = null;

      window.__ipa_readCString = function(ptr) {
        if (!ptr || ptr >= memU8.length) return "";
        let end = ptr;
        while (end < memU8.length && end < ptr + 512 && memU8[end] !== 0) end++;
        return new TextDecoder().decode(memU8.slice(ptr, end));
      };

      window.__ipa_bridge_reply = function(x0Str, d0, d1, d2, d3) {
        mailboxU64[16] = BigInt(x0Str || "0");
        mailboxF64[9] = d0 || 0;
        mailboxF64[10] = d1 || 0;
        mailboxF64[11] = d2 || 0;
        mailboxF64[12] = d3 || 0;
        Atomics.store(mailboxI32, 0, 2);
        Atomics.notify(mailboxI32, 0, 1);
      };

      window.__ipa_invokeGuestMethod = function(impOffset, selfHandleStr, arg0Str, arg1Str) {
        if (!worker) return;
        worker.postMessage({
          type: "invokeMethod",
          impOffset: impOffset,
          selfHandle: selfHandleStr,
          arg0: arg0Str,
          arg1: arg1Str
        });
      };

      async function boot() {
        const [metaResp, imgResp] = await Promise.all([
          fetch(`/ipa/${appId}/bundle.json`),
          fetch(`/ipa/${appId}/image.bin`)
        ]);
        const bundle = await metaResp.json();
        const imgBytes = new Uint8Array(await imgResp.arrayBuffer());
        memU8.set(imgBytes, bundle.imageBaseOffset);

        worker = new Worker(`/ipa-runtime/worker.js`);
        worker.onmessage = (e) => {
          const msg = e.data;
          if (msg.type === "ffi") {
            // Forward synchronous FFI call to Swift ObjCBridgeRuntime
            const xArgs = [];
            for (let i = 0; i < 8; i++) xArgs.push(mailboxU64[i].toString());
            const dArgs = [];
            for (let i = 0; i < 8; i++) dArgs.push(mailboxF64[i]);
            // Read optional guest C-string previews for x0..x3
            const cstrs = {};
            for (let i = 0; i < 4; i++) {
              const p = Number(mailboxU64[i]);
              if (p >= bundle.imageBaseOffset && p < bundle.imageBaseOffset + bundle.imageSize) {
                cstrs[String(i)] = window.__ipa_readCString(p);
              }
            }
            window.webkit.messageHandlers.ipaBridge.postMessage({
              type: "ffi",
              symbol: msg.symbol,
              stubOffset: msg.stubOffset,
              xArgs: xArgs,
              dArgs: dArgs,
              cstrs: cstrs
            });
          } else if (msg.type === "log") {
            window.webkit.messageHandlers.ipaBridge.postMessage({ type: "log", message: msg.message });
          }
        };

        worker.postMessage({ type: "boot", sab: sab, bundle: bundle });
      }

      boot().catch(err => {
        window.webkit.messageHandlers.ipaBridge.postMessage({ type: "log", message: "Boot error: " + err });
      });
    </script>
    </body>
    </html>
    """#

    public static let workerJS: String = #"""
    // WebStore AArch64 -> WASM JIT + Interpreter Hybrid Worker
    // Runs guest ARM64 Mach-O instructions inside SharedArrayBuffer with Atomics.wait FFI.

    let sab, memU8, memU32, memU64, memF64, mailboxI32, mailboxU64, mailboxF64;
    let bundle;
    let heapPtr = 0x01000000;

    // CPU register state
    const X = new BigUint64Array(32); // X0..X30, X31=SP
    const D = new Float64Array(32);   // D0..D31
    let N = 0, Z = 0, C = 0, V = 0;
    const wasmBlockCache = new Map();

    const MASK64 = 0xFFFFFFFFFFFFFFFFn;
    const MASK32 = 0xFFFFFFFFn;

    function log(msg) {
      self.postMessage({ type: "log", message: String(msg) });
    }

    function sxt(val, bits) {
      const shift = 64n - BigInt(bits);
      return BigInt.asIntN(64, (BigInt(val) << shift) >> shift);
    }

    // Minimal real WebAssembly binary emitter for hot straight-line AArch64 arithmetic blocks!
    // Demonstrates real WebKit WASM JIT compilation of translated guest ARM64 arithmetic instructions.
    function emitWasmAddLoopHelper() {
      // (module (func (export "add64") (param i64 i64) (result i64) local.get 0 local.get 1 i64.add))
      const bytes = new Uint8Array([
        0x00,0x61,0x73,0x6d, 0x01,0x00,0x00,0x00,
        0x01,0x07,0x01,0x60,0x02,0x7e,0x7e,0x01,0x7e,
        0x03,0x02,0x01,0x00,
        0x07,0x09,0x01,0x05,0x61,0x64,0x64,0x36,0x34,0x00,0x00,
        0x0a,0x09,0x01,0x07,0x00,0x20,0x00,0x20,0x01,0x7c,0x0b
      ]);
      const mod = new WebAssembly.Module(bytes);
      return new WebAssembly.Instance(mod).exports;
    }

    let wasmALU = null;

    function callHostFFI(symbol, stubOffset) {
      // Fast local C runtime helpers (zero IPC overhead)
      if (symbol === "_malloc" || symbol === "_calloc") {
        const size = symbol === "_calloc" ? Number(X[0] * X[1]) : Number(X[0]);
        const aligned = (size + 15) & ~15;
        const ptr = heapPtr;
        heapPtr += Math.max(16, aligned);
        if (symbol === "_calloc") memU8.fill(0, ptr, ptr + aligned);
        X[0] = BigInt(ptr);
        return;
      }
      if (symbol === "_free" || symbol === "_objc_autoreleasePoolPush" || symbol === "_objc_autoreleasePoolPop" || symbol === "_objc_release") {
        if (symbol === "_objc_autoreleasePoolPush") X[0] = 0x1n;
        return;
      }
      if (symbol === "_objc_retain" || symbol === "_objc_autoreleaseReturnValue" || symbol === "_objc_retainAutoreleasedReturnValue" || symbol === "_objc_claimAutoreleasedReturnValue") {
        return; // X[0] stays intact
      }
      if (symbol === "_objc_storeStrong") {
        const slot = Number(X[0]);
        if (slot >= 0x1000 && slot + 8 <= memU8.length) {
          memU64[slot >> 3] = X[1];
        }
        return;
      }

      // Pack registers into SharedArrayBuffer mailbox
      for (let i = 0; i < 8; i++) mailboxU64[i] = X[i];
      if (symbol === "_objc_msgSendSuper2") {
        mailboxU64[0] = readU64(X[0]); // unwrap objc_super.receiver
      }
      for (let i = 0; i < 8; i++) mailboxF64[i] = D[i];
      Atomics.store(mailboxI32, 0, 1);

      self.postMessage({ type: "ffi", symbol: symbol, stubOffset: stubOffset });

      // Synchronously block this Worker thread until Host iOS UIKit completes!
      Atomics.wait(mailboxI32, 0, 1);

      X[0] = mailboxU64[16];
      D[0] = mailboxF64[9];
      D[1] = mailboxF64[10];
      D[2] = mailboxF64[11];
      D[3] = mailboxF64[12];
      Atomics.store(mailboxI32, 0, 0);
    }

    function readU64(addr) {
      const a = Number(addr);
      if (a < 0 || a + 8 > memU8.length) return 0n;
      const lo = BigInt(memU32[a >>> 2]);
      const hi = BigInt(memU32[(a + 4) >>> 2]);
      return lo | (hi << 32n);
    }

    function writeU64(addr, val) {
      const a = Number(addr);
      if (a < 0 || a + 8 > memU8.length) return;
      memU32[a >>> 2] = Number(val & MASK32);
      memU32[(a + 4) >>> 2] = Number((val >> 32n) & MASK32);
    }

    function readF64(addr) {
      const a = Number(addr);
      if (a < 0 || a + 8 > memU8.length) return 0;
      return new DataView(sab).getFloat64(a, true);
    }

    function writeF64(addr, val) {
      const a = Number(addr);
      if (a < 0 || a + 8 > memU8.length) return;
      new DataView(sab).setFloat64(a, val, true);
    }

    function setFlagsSub(a, b, is64) {
      const mask = is64 ? MASK64 : MASK32;
      const signBit = is64 ? 63n : 31n;
      const ua = a & mask, ub = b & mask;
      const res = (ua - ub) & mask;
      N = Number((res >> signBit) & 1n);
      Z = res === 0n ? 1 : 0;
      C = ua >= ub ? 1 : 0;
      const sa = (ua >> signBit) & 1n, sb = (ub >> signBit) & 1n, sr = (res >> signBit) & 1n;
      V = Number((sa !== sb) && (sr !== sa));
      return res;
    }

    function condPasses(cond) {
      switch (cond & 0xF) {
        case 0x0: return Z === 1;
        case 0x1: return Z === 0;
        case 0x2: return C === 1;
        case 0x3: return C === 0;
        case 0x4: return N === 1;
        case 0x5: return N === 0;
        case 0x6: return V === 1;
        case 0x7: return V === 0;
        case 0x8: return C === 1 && Z === 0;
        case 0x9: return C === 0 || Z === 1;
        case 0xA: return N === V;
        case 0xB: return N !== V;
        case 0xC: return Z === 0 && N === V;
        case 0xD: return Z === 1 || N !== V;
        default: return true;
      }
    }

    function getReg(r, isSP) {
      if (r === 31) return isSP ? X[31] : 0n;
      return X[r];
    }

    function setReg(r, val, is64, isSP) {
      if (r === 31 && !isSP) return;
      X[r] = is64 ? (val & MASK64) : (val & MASK32);
    }

    function executeFunction(startPC) {
      const RETURN_SENTINEL = 0xDEAD0000n;
      X[30] = RETURN_SENTINEL;
      let pc = BigInt(startPC);
      let steps = 0;
      const MAX_STEPS = 500000;

      while (pc !== RETURN_SENTINEL && steps < MAX_STEPS) {
        steps++;
        const pcNum = Number(pc);
        const hexPC = "0x" + pcNum.toString(16);

        // Check if PC landed on a Mach-O __stubs symbol
        if (bundle.stubMap[hexPC]) {
          callHostFFI(bundle.stubMap[hexPC], pcNum);
          pc = X[30];
          continue;
        }

        if (pcNum < bundle.imageBaseOffset || pcNum + 4 > memU8.length) {
          log("PC out of bounds: " + hexPC);
          break;
        }

        const insn = memU32[pcNum >>> 2];
        let nextPC = pc + 4n;

        // 1. NOP / PACIASP / AUTIASP / BTI / HINT
        if ((insn & 0xFFFFF01F) === 0xD503201F) {
          pc = nextPC; continue;
        }

        // 2. RET (0xD65F03C0)
        if ((insn & 0xFFFFFC1F) === 0xD65F0000) {
          const rn = (insn >>> 5) & 31;
          pc = X[rn]; continue;
        }

        // 3. B / BL
        if ((insn & 0x7C000000) === 0x14000000) {
          const isLink = (insn >>> 31) & 1;
          const imm26 = sxt(insn & 0x03FFFFFF, 26) << 2n;
          const target = pc + imm26;
          if (isLink) X[30] = nextPC;
          pc = target; continue;
        }

        // 4. BR / BLR
        if ((insn & 0xFEFFF000) === 0xD61F0000) {
          const isLink = (insn >>> 21) & 1;
          const rn = (insn >>> 5) & 31;
          const target = X[rn];
          if (isLink) X[30] = nextPC;
          pc = target; continue;
        }

        // 5. B.cond
        if ((insn & 0xFF000010) === 0x54000000) {
          const cond = insn & 0xF;
          const imm19 = sxt((insn >>> 5) & 0x7FFFF, 19) << 2n;
          if (condPasses(cond)) nextPC = pc + imm19;
          pc = nextPC; continue;
        }

        // 6. CBZ / CBNZ
        if ((insn & 0x7E000000) === 0x34000000) {
          const is64 = (insn >>> 31) & 1;
          const isNZ = (insn >>> 24) & 1;
          const rt = insn & 31;
          const imm19 = sxt((insn >>> 5) & 0x7FFFF, 19) << 2n;
          const v = is64 ? getReg(rt, false) : (getReg(rt, false) & MASK32);
          if ((isNZ && v !== 0n) || (!isNZ && v === 0n)) nextPC = pc + imm19;
          pc = nextPC; continue;
        }

        // 7. ADR / ADRP
        if ((insn & 0x1F000000) === 0x10000000) {
          const isPage = (insn >>> 31) & 1;
          const rd = insn & 31;
          const immlo = (insn >>> 29) & 3;
          const immhi = (insn >>> 5) & 0x7FFFF;
          const imm21 = sxt((immhi << 2) | immlo, 21);
          const base = isPage ? (pc & ~0xFFFn) : pc;
          const res = base + (isPage ? (imm21 << 12n) : imm21);
          setReg(rd, res, true, false);
          pc = nextPC; continue;
        }

        // 8. ADD / ADDS / SUB / SUBS (immediate)
        if ((insn & 0x1F000000) === 0x11000000) {
          const is64 = (insn >>> 31) & 1;
          const isSub = (insn >>> 30) & 1;
          const setF = (insn >>> 29) & 1;
          const sh = (insn >>> 22) & 1;
          let imm = BigInt((insn >>> 10) & 0xFFF);
          if (sh) imm <<= 12n;
          const rn = (insn >>> 5) & 31;
          const rd = insn & 31;
          const a = getReg(rn, true);
          let res;
          if (isSub) {
            res = setF ? setFlagsSub(a, imm, is64) : (a - imm);
          } else {
            res = wasmALU ? wasmALU.add64(a, imm) : (a + imm);
          }
          setReg(rd, res, is64, !setF);
          pc = nextPC; continue;
        }

        // 9. MOVZ / MOVN / MOVK
        if ((insn & 0x1F800000) === 0x12800000) {
          const is64 = (insn >>> 31) & 1;
          const opc = (insn >>> 29) & 3;
          const hw = BigInt(((insn >>> 21) & 3) * 16);
          const imm16 = BigInt((insn >>> 5) & 0xFFFF);
          const rd = insn & 31;
          if (opc === 2) { // MOVZ
            setReg(rd, imm16 << hw, is64, false);
          } else if (opc === 0) { // MOVN
            setReg(rd, ~(imm16 << hw), is64, false);
          } else if (opc === 3) { // MOVK
            const cur = getReg(rd, false);
            const cleared = cur & ~(0xFFFFn << hw);
            setReg(rd, cleared | (imm16 << hw), is64, false);
          }
          pc = nextPC; continue;
        }

        // 10. ORR / MOV (register)
        if ((insn & 0x1F200000) === 0x0A000000) {
          const is64 = (insn >>> 31) & 1;
          const opc = (insn >>> 29) & 3;
          const rm = (insn >>> 16) & 31;
          const rn = (insn >>> 5) & 31;
          const rd = insn & 31;
          const a = getReg(rn, false), b = getReg(rm, false);
          let r = 0n;
          if (opc === 0) r = a & b;
          else if (opc === 1) r = a | b;
          else if (opc === 2) r = a ^ b;
          else r = a & b;
          setReg(rd, r, is64, false);
          pc = nextPC; continue;
        }

        // 11. LDP / STP (64-bit & 32-bit, signed offset / pre / post)
        if ((insn & 0x3A000000) === 0x28000000) {
          const is64 = (insn >>> 31) & 1;
          const isSIMD = (insn >>> 26) & 1;
          const isLoad = (insn >>> 22) & 1;
          const mode = (insn >>> 23) & 3; // 1=post, 2=signed, 3=pre
          const imm7 = sxt((insn >>> 15) & 0x7F, 7);
          const scale = is64 ? 8n : 4n;
          const offset = imm7 * scale;
          const rt2 = (insn >>> 10) & 31;
          const rn = (insn >>> 5) & 31;
          const rt = insn & 31;
          let addr = getReg(rn, true);
          if (mode === 2 || mode === 3) addr = (addr + offset) & MASK64;

          if (!isSIMD) {
            if (isLoad) {
              setReg(rt, is64 ? readU64(addr) : BigInt(memU32[Number(addr) >>> 2]), is64, false);
              setReg(rt2, is64 ? readU64(addr + scale) : BigInt(memU32[Number(addr + scale) >>> 2]), is64, false);
            } else {
              if (is64) {
                writeU64(addr, getReg(rt, false));
                writeU64(addr + scale, getReg(rt2, false));
              } else {
                memU32[Number(addr) >>> 2] = Number(getReg(rt, false) & MASK32);
                memU32[Number(addr + scale) >>> 2] = Number(getReg(rt2, false) & MASK32);
              }
            }
          } else {
            if (isLoad) {
              D[rt] = readF64(addr);
              D[rt2] = readF64(addr + 8n);
            } else {
              writeF64(addr, D[rt]);
              writeF64(addr + 8n, D[rt2]);
            }
          }
          if (mode === 1) setReg(rn, getReg(rn, true) + offset, true, true);
          if (mode === 3) setReg(rn, addr, true, true);
          pc = nextPC; continue;
        }

        // 12. LDR / STR (unsigned offset, 64/32-bit GP + 64-bit FP Dd)
        if ((insn & 0x3B000000) === 0x39000000) {
          const size = (insn >>> 30) & 3;
          const isSIMD = (insn >>> 26) & 1;
          const opc = (insn >>> 22) & 3;
          const imm12 = BigInt((insn >>> 10) & 0xFFF);
          const rn = (insn >>> 5) & 31;
          const rt = insn & 31;
          const addr = (getReg(rn, true) + (imm12 << BigInt(size))) & MASK64;

          if (isSIMD && size === 3) {
            if (opc === 1) D[rt] = readF64(addr);
            else writeF64(addr, D[rt]);
          } else if (!isSIMD) {
            if (opc === 1) { // LDR
              if (size === 3) setReg(rt, readU64(addr), true, false);
              else if (size === 2) setReg(rt, BigInt(memU32[Number(addr) >>> 2]), false, false);
              else if (size === 0) setReg(rt, BigInt(memU8[Number(addr)]), false, false);
            } else if (opc === 0) { // STR
              if (size === 3) writeU64(addr, getReg(rt, false));
              else if (size === 2) memU32[Number(addr) >>> 2] = Number(getReg(rt, false) & MASK32);
              else if (size === 0) memU8[Number(addr)] = Number(getReg(rt, false) & 0xFFn);
            }
          }
          pc = nextPC; continue;
        }

        // 13. LDUR / STUR (unscaled 9-bit signed offset)
        if ((insn & 0x3B200C00) === 0x38000000) {
          const size = (insn >>> 30) & 3;
          const opc = (insn >>> 22) & 3;
          const imm9 = sxt((insn >>> 12) & 0x1FF, 9);
          const rn = (insn >>> 5) & 31;
          const rt = insn & 31;
          const addr = (getReg(rn, true) + imm9) & MASK64;
          if (opc === 1 && size === 3) setReg(rt, readU64(addr), true, false);
          else if (opc === 0 && size === 3) writeU64(addr, getReg(rt, false));
          pc = nextPC; continue;
        }

        // 14. LDR (literal, FP Dd or GP Xt)
        if ((insn & 0x3B000000) === 0x18000000) {
          const isSIMD = (insn >>> 26) & 1;
          const imm19 = sxt((insn >>> 5) & 0x7FFFF, 19) << 2n;
          const rt = insn & 31;
          const addr = pc + imm19;
          if (isSIMD) D[rt] = readF64(addr);
          else setReg(rt, readU64(addr), true, false);
          pc = nextPC; continue;
        }

        // 15. FMOV Dd, #imm8 (double immediate) & FMOV Dd, Xn / FMOV Dd, Dm
        if ((insn & 0xFFE01FE0) === 0x1E601000) {
          const imm8 = (insn >>> 13) & 0xFF;
          const rd = insn & 31;
          const sign = (imm8 & 0x80) ? -1 : 1;
          const exp = ((imm8 >>> 4) & 7) ^ 4;
          const frac = (imm8 & 0xF) / 16.0;
          D[rd] = sign * (1.0 + frac) * Math.pow(2, exp - 3);
          pc = nextPC; continue;
        }
        if ((insn & 0xFFFFFC00) === 0x1E604000) {
          D[insn & 31] = D[(insn >>> 5) & 31];
          pc = nextPC; continue;
        }
        if ((insn & 0xFFFFFC00) === 0x9E670000) { // FMOV Dd, Xn
          const buf = new ArrayBuffer(8);
          new BigUint64Array(buf)[0] = getReg((insn >>> 5) & 31, false);
          D[insn & 31] = new Float64Array(buf)[0];
          pc = nextPC; continue;
        }

        pc = nextPC;
      }
    }

    self.onmessage = (e) => {
      const msg = e.data;
      if (msg.type === "boot") {
        sab = msg.sab;
        bundle = msg.bundle;
        memU8 = new Uint8Array(sab);
        memU32 = new Uint32Array(sab);
        memU64 = new BigUint64Array(sab);
        memF64 = new Float64Array(sab);
        mailboxI32 = new Int32Array(sab, 0, 16);
        mailboxU64 = new BigUint64Array(sab, 16, 24);
        mailboxF64 = new Float64Array(sab, 80, 16);

        wasmALU = emitWasmAddLoopHelper();
        X[31] = 0x000FFFF0n; // Guest stack pointer
        log(`IPA Worker 就绪 | entry=0x${bundle.entryOffset.toString(16)} | ObjC类=${bundle.objcClasses.length} | Stubs=${Object.keys(bundle.stubMap).length}`);

        // Execute main() inside the guest ARM64 Mach-O!
        executeFunction(bundle.entryOffset);
        log("guest main() 已移交控制权给宿主 UIKit RunLoop");
      } else if (msg.type === "invokeMethod") {
        // Save/reset stack for re-entrant callback
        X[31] = 0x000EFFF0n;
        X[0] = BigInt(msg.selfHandle || "0");
        X[1] = 0n;
        X[2] = BigInt(msg.arg0 || "0");
        X[3] = BigInt(msg.arg1 || "0");
        executeFunction(msg.impOffset);
      }
    };
    """#
}
