`ifndef LM_REGION_PKG_SV
`define LM_REGION_PKG_SV

// Fixed physical-region descriptions shared by local predecoders. No CSR or
// runtime table is implied. Properties, routing and issue policy are distinct.
package lm_region_pkg;
    localparam int unsigned REGION_RULES = 12;
    localparam logic [31:0] DM_MASK = 32'hffff_f000;

    typedef enum logic [1:0] {
        MEM_UNKNOWN = 2'd0, MEM_MAIN = 2'd1, MEM_IO = 2'd2
    } memory_kind_e;

    typedef struct packed {
        logic word_only;
        logic readable;
        logic writable;
        logic executable;
        logic read_idempotent;
        logic write_idempotent;
        logic cacheable;
        memory_kind_e kind;
        // The implemented RV32A word-operation subset, not all AMO PMA levels
        // or the architectural LR/SC eventual-success guarantee.
        logic amo_word;
        logic lrsc_word;
    } pma_attr_t;
    typedef struct packed {
        logic debug;
        logic sram;
    } route_attr_t;
    typedef struct packed {
        logic forwardable;
        logic ex_direct;
    } lsu_policy_t;
    typedef struct packed {
        pma_attr_t pma;
        lsu_policy_t policy;
        route_attr_t route;
    } request_attr_t;
    typedef struct packed {
        logic word_only;
        logic readable, writable, executable, read_idempotent, write_idempotent;
        logic kind, cacheable, amo_word, lrsc_word, debug, sram, forwardable, ex_direct;
    } attr_select_t;
    typedef struct packed {
        logic enabled;
        logic [31:0] base;
        logic [31:0] mask;
    } region_t;
    typedef struct packed {
        region_t region;
        attr_select_t update_fields;
        request_attr_t value;
    } region_rule_t;
    typedef region_rule_t [REGION_RULES-1:0] region_map_t;

    function automatic region_t region(input logic [31:0] base, mask,
                                        input logic enabled);
        return {enabled, base, mask};
    endfunction
    function automatic logic region_matches(input logic [31:0] addr, input region_t r);
        return r.enabled && ((addr & r.mask) == r.base);
    endfunction
    function automatic logic overlaps(input region_t a, b);
        return a.enabled && b.enabled && (((a.base ^ b.base) & a.mask & b.mask) == 0);
    endfunction

    // Highest-index matching update wins PER FIELD. Independent overlapping
    // descriptions (e.g. atomic SRAM and forwarding) therefore compose without
    // conflating their meanings. No match does not imply PMA access permission.
    function automatic request_attr_t decode(input logic [31:0] addr,
                                              input region_map_t map);
        request_attr_t result;
        result = '0;
        result.pma.kind = MEM_UNKNOWN;
        result.policy.ex_direct = 1'b1;
        for (int i = 0; i < REGION_RULES; i++) begin
            if (region_matches(addr, map[i].region)) begin
                if (map[i].update_fields.word_only) result.pma.word_only = map[i].value.pma.word_only;
                if (map[i].update_fields.readable) result.pma.readable = map[i].value.pma.readable;
                if (map[i].update_fields.writable) result.pma.writable = map[i].value.pma.writable;
                if (map[i].update_fields.executable) result.pma.executable = map[i].value.pma.executable;
                if (map[i].update_fields.read_idempotent)
                    result.pma.read_idempotent = map[i].value.pma.read_idempotent;
                if (map[i].update_fields.write_idempotent)
                    result.pma.write_idempotent = map[i].value.pma.write_idempotent;
                if (map[i].update_fields.kind) result.pma.kind = map[i].value.pma.kind;
                if (map[i].update_fields.cacheable) result.pma.cacheable = map[i].value.pma.cacheable;
                if (map[i].update_fields.amo_word) result.pma.amo_word = map[i].value.pma.amo_word;
                if (map[i].update_fields.lrsc_word) result.pma.lrsc_word = map[i].value.pma.lrsc_word;
                if (map[i].update_fields.debug) result.route.debug = map[i].value.route.debug;
                if (map[i].update_fields.sram) result.route.sram = map[i].value.route.sram;
                if (map[i].update_fields.forwardable)
                    result.policy.forwardable = map[i].value.policy.forwardable;
                if (map[i].update_fields.ex_direct) result.policy.ex_direct = map[i].value.policy.ex_direct;
            end
        end
        return result;
    endfunction

    // Check every byte, including holes described by non-contiguous masks.
    // A 33-bit sum rejects RV32 wraparound. Unknown memory is never admitted.
    function automatic logic access_allowed(input logic [31:0] addr,
                                              input logic [1:0] size,
                                              input logic read_access, write_access, execute_access,
                                              input region_map_t map);
        logic allowed;
        logic [32:0] byte_addr;
        request_attr_t attr;
        allowed = (size != 2'b11) && (read_access || write_access || execute_access);
        for (int b = 0; b < 4; b++) begin
            byte_addr = {1'b0, addr} + 33'(b);
            attr = decode(byte_addr[31:0], map);
            if (b < (1 << size)) begin
                allowed &= !byte_addr[32] && (attr.pma.kind != MEM_UNKNOWN);
                allowed &= !attr.pma.word_only || size == 2'd2;
                allowed &= !read_access || attr.pma.readable;
                allowed &= !write_access || attr.pma.writable;
                allowed &= !execute_access || (attr.pma.executable &&
                           attr.pma.read_idempotent && (attr.pma.kind == MEM_MAIN));
            end
        end
        return allowed;
    endfunction

    function automatic logic atomic_access_allowed(input logic [31:0] addr,
                                                     input logic lr, sc,
                                                     input region_map_t map);
        logic allowed;
        request_attr_t attr;
        allowed = access_allowed(addr, 2'd2, !sc, !lr, 1'b0, map);
        for (int b = 0; b < 4; b++) begin
            attr = decode(addr + 32'(b), map);
            allowed &= (lr || sc) ? attr.pma.lrsc_word : attr.pma.amo_word;
        end
        return allowed;
    endfunction

    // Any I/O or non-idempotent byte requires an ordered access. Do not infer
    // whole-transfer policy from the first byte when overlays can split it.
    function automatic logic access_is_ordered(input logic [31:0] addr,
                                                input logic [1:0] size,
                                                input logic read_access, write_access,
                                                input region_map_t map);
        logic ordered;
        request_attr_t attr;
        ordered = 1'b0;
        for (int b = 0; b < 4; b++) begin
            attr = decode(addr + 32'(b), map);
            if (b < (1 << size))
                ordered |= (attr.pma.kind == MEM_IO) ||
                           (read_access && !attr.pma.read_idempotent) ||
                           (write_access && !attr.pma.write_idempotent);
        end
        return ordered;
    endfunction

    // A cacheable byte must match a rule that sets cacheable. Check whether
    // any such rule can share an aligned line with a sub-line overlay.
    function automatic logic uniform_cacheable_lines(input region_map_t map);
        logic uniform;
        uniform = 1'b1;
        for (int i = 0; i < REGION_RULES; i++) begin
            for (int j = 0; j < REGION_RULES; j++) begin
                if (map[i].region.enabled && map[i].update_fields.cacheable && map[i].value.pma.cacheable &&
                    map[j].region.enabled && map[j].region.mask[4:0] != 0 &&
                    (((map[i].region.base[31:5] ^ map[j].region.base[31:5]) &
                      map[i].region.mask[31:5] & map[j].region.mask[31:5]) == 0))
                    uniform = 1'b0;
            end
        end
        return uniform;
    endfunction

    // A rule that distinguishes offsets inside a 32-byte cache line can
    // affect that line only when its masked upper address bits also match.
    function automatic logic line_uniform(input logic [31:0] addr, input region_map_t map);
        logic uniform;
        uniform = 1'b1;
        for (int i = 0; i < REGION_RULES; i++)
            if (map[i].region.enabled && map[i].region.mask[4:0] != 0 &&
                ((addr[31:5] & map[i].region.mask[31:5]) ==
                 (map[i].region.base[31:5] & map[i].region.mask[31:5])))
                uniform = 1'b0;
        return uniform;
    endfunction

    // An aligned word needs a single decode when every rule ignores its two
    // byte-offset bits.
    function automatic logic word_uniform(input region_map_t map);
        logic uniform;
        uniform = 1;
        for (int i = 0; i < REGION_RULES; i++)
            uniform &= !map[i].region.enabled || map[i].region.mask[1:0] == 0;
        return uniform;
    endfunction

    function automatic logic access_allowed_aligned(input logic [31:0] addr,
                                                      input logic [1:0] size,
                                                      input logic read_access, write_access, execute_access,
                                                      input region_map_t map);
        request_attr_t attr;
        if (size == 3 || (size == 1 && addr[0]) || (size == 2 && |addr[1:0])) return 0;
        if (!word_uniform(map))
            return access_allowed(addr, size, read_access, write_access, execute_access, map);
        attr = decode(addr, map);
        return (read_access || write_access || execute_access) &&
               attr.pma.kind != MEM_UNKNOWN && (!attr.pma.word_only || size == 2) &&
               (!read_access || attr.pma.readable) &&
               (!write_access || attr.pma.writable) &&
               (!execute_access || (attr.pma.executable && attr.pma.read_idempotent &&
                                    attr.pma.kind == MEM_MAIN));
    endfunction

    function automatic logic atomic_access_allowed_aligned(input logic [31:0] addr,
                                                             input logic lr, sc,
                                                             input region_map_t map);
        request_attr_t attr;
        if (|addr[1:0]) return 0;
        if (!word_uniform(map)) return atomic_access_allowed(addr, lr, sc, map);
        attr = decode(addr, map);
        return access_allowed_aligned(addr, 2'd2, !sc, !lr, 1'b0, map) &&
               ((lr || sc) ? attr.pma.lrsc_word : attr.pma.amo_word);
    endfunction

    // Used only for accepted aligned LSU transfers. The EX result on a
    // misaligned operation is discarded by the existing misalignment guard.
    function automatic logic access_is_ordered_aligned(input logic [31:0] addr,
                                                        input logic [1:0] size,
                                                        input logic read_access, write_access,
                                                        input region_map_t map);
        request_attr_t attr;
        if (!word_uniform(map)) return access_is_ordered(addr, size, read_access, write_access, map);
        attr = decode(addr, map);
        return attr.pma.kind == MEM_IO || (read_access && !attr.pma.read_idempotent) ||
               (write_access && !attr.pma.write_idempotent);
    endfunction

    // Physical protection boundary for aligned demand words and 32-byte
    // refill candidates. Reject unreachable PA bits before selecting addr32.
    // OR with a byte offset is exact after the power-of-two alignment check;
    // it also avoids introducing a carry chain into each byte decode.
    function automatic logic physical_span_allowed(input logic [33:0] addr,
                                                     input logic [5:0] bytes,
                                                     input logic read_access, write_access, execute_access,
                                                     input region_map_t map);
        logic allowed;
        request_attr_t attr;
        if (|addr[33:32] || !(bytes == 1 || bytes == 2 || bytes == 4 || bytes == 32) ||
            ((addr & (34'(bytes) - 34'd1)) != 0)) return 0;
        if (bytes != 32)
            return access_allowed_aligned(addr[31:0], bytes == 1 ? 2'd0 : bytes == 2 ? 2'd1 : 2'd2,
                                          read_access, write_access, execute_access, map);
        allowed = read_access || write_access || execute_access;
        for (int b = 0; b < 32; b++) begin
            attr = decode(addr[31:0] | 32'(b), map);
            allowed &= attr.pma.kind != MEM_UNKNOWN && !attr.pma.word_only;
            allowed &= !read_access || attr.pma.readable;
            allowed &= !write_access || attr.pma.writable;
            allowed &= !execute_access || (attr.pma.executable && attr.pma.read_idempotent &&
                                           attr.pma.kind == MEM_MAIN);
        end
        return allowed;
    endfunction

    // Cacheability never grants permission by itself. Callers must also pass
    // physical_span_allowed and PMP for the requested access type.
    function automatic logic physical_span_cacheable(input logic [33:0] addr,
                                                       input logic [5:0] bytes,
                                                       input region_map_t map);
        logic cacheable;
        request_attr_t attr;
        if (|addr[33:32] || !(bytes == 1 || bytes == 2 || bytes == 4 || bytes == 32) ||
            ((addr & (34'(bytes) - 34'd1)) != 0)) return 0;
        cacheable = 1;
        for (int b = 0; b < 32; b++) begin
            attr = decode(addr[31:0] | 32'(b), map);
            if (b < bytes)
                cacheable &= attr.pma.cacheable && attr.pma.kind == MEM_MAIN && attr.pma.read_idempotent;
        end
        return cacheable;
    endfunction

    function automatic logic valid_map(input region_map_t map);
        logic valid;
        valid = 1'b1;
        for (int i = 0; i < REGION_RULES; i++) begin
            if (map[i].region.enabled) begin
                valid &= ((map[i].region.base & ~map[i].region.mask) == 0);
                if (map[i].update_fields.kind)
                    valid &= ((map[i].value.pma.kind == MEM_UNKNOWN) ||
                              (map[i].value.pma.kind == MEM_MAIN) ||
                              (map[i].value.pma.kind == MEM_IO));
            end
        end
        return valid;
    endfunction

    // The current wrapper has one physical DM target. A custom map may change
    // attributes independently, but must still describe this actual wiring.
    function automatic logic debug_routes_valid(input region_map_t map,
                                                 input logic [31:0] dm_base);
        logic found, valid;
        found = 1'b0;
        valid = 1'b1;
        for (int i = 0; i < REGION_RULES; i++) begin
            if (map[i].region.enabled && map[i].update_fields.debug) begin
                found = 1'b1;
                valid &= map[i].value.route.debug &&
                         (map[i].region.base == dm_base) && (map[i].region.mask == DM_MASK);
            end
        end
        return found && valid;
    endfunction

    // The physical SRAM target must agree with the map used by every master.
    // Conservatively accept positive exact-window rules, like the DM contract.
    function automatic logic sram_routes_valid(input region_map_t map,
                                               input logic [31:0] base, mask);
        logic found, valid;
        found = 1'b0;
        valid = 1'b1;
        for (int i = 0; i < REGION_RULES; i++) begin
            if (map[i].region.enabled && map[i].update_fields.sram) begin
                found = 1'b1;
                valid &= map[i].value.route.sram &&
                         (map[i].region.base == (base & mask)) &&
                         (map[i].region.mask == mask);
            end
        end
        return found && valid;
    endfunction

    // Sufficient compile-time proof for reusing queued forwarding metadata as
    // SRAM membership. Custom overlays may make this false; use SRAM decode
    // in that case rather than assuming scalar defaults describe the map.
    function automatic logic forwarding_is_window(input region_map_t map,
                                                   input logic [31:0] base, mask);
        logic found, valid;
        found = 1'b0;
        valid = 1'b1;
        for (int i = 0; i < REGION_RULES; i++) begin
            if (map[i].region.enabled && map[i].update_fields.forwardable) begin
                found = 1'b1;
                valid &= map[i].value.policy.forwardable &&
                         (map[i].region.base == (base & mask)) &&
                         (map[i].region.mask == mask);
            end
        end
        return found && valid;
    endfunction

    // Conservative configuration contract: any positively admitted atomic
    // region must be disjoint from every positive debug-route region. Later
    // deny overrides do not relax this contract (as in the existing checker).
    function automatic logic atomic_routes_valid(input region_map_t map);
        logic valid;
        valid = 1'b1;
        for (int i = 0; i < REGION_RULES; i++) begin
            for (int j = 0; j < REGION_RULES; j++) begin
                if ((map[i].update_fields.amo_word && map[i].value.pma.amo_word) ||
                    (map[i].update_fields.lrsc_word && map[i].value.pma.lrsc_word)) begin
                    if (map[j].update_fields.debug && map[j].value.route.debug)
                        valid &= !overlaps(map[i].region, map[j].region);
                end
            end
        end
        return valid;
    endfunction

    // Compatibility adapter for scalar platform parameters. SRAM membership
    // and forwarding policy have independent windows.
    // Old mask-normalizing selectors retain normalization; route keeps its
    // exact-base convention. mask=0 disables only EX exclusion, not all rules.
    function automatic region_map_t legacy_map(
        input logic [31:0] forward_base, forward_mask,
        input logic [31:0] exclude_base, exclude_mask,
        input logic [31:0] route_base, route_mask,
        input logic [31:0] atomic_base, atomic_mask,
        input logic atomic2_enable,
        input logic [31:0] atomic2_base, atomic2_mask,
        input logic [31:0] sram_base, sram_mask
    );
        region_map_t map;
        map = '0;
        map[0].region = region(forward_base & forward_mask, forward_mask, 1'b1);
        map[0].update_fields.forwardable = 1'b1;
        map[0].value.policy.forwardable = 1'b1;
        map[1].region = region(sram_base & sram_mask, sram_mask, 1'b1);
        map[1].update_fields.sram = 1'b1;
        map[1].value.route.sram = 1'b1;
        map[2].region = region(route_base, route_mask, 1'b1);
        map[2].update_fields.debug = 1'b1;
        map[2].value.route.debug = 1'b1;
        map[3].region = region(exclude_base & exclude_mask, exclude_mask, |exclude_mask);
        map[3].update_fields.ex_direct = 1'b1;
        map[4].region = region(atomic_base & atomic_mask, atomic_mask, 1'b1);
        map[4].update_fields.amo_word = 1'b1;
        map[4].update_fields.lrsc_word = 1'b1;
        map[4].value.pma.amo_word = 1'b1;
        map[4].value.pma.lrsc_word = 1'b1;
        map[5] = map[4];
        map[5].region = region(atomic2_base & atomic2_mask, atomic2_mask, atomic2_enable);
        return map;
    endfunction
endpackage
`endif
