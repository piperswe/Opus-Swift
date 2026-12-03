// SILK excitation coding from silk/encode_pulses.c, shell_coder.c and code_signs.c.
extension RangeEncoder {
    mutating func silkSymbol(_ value: Int, _ table: [Int], offset: Int = 0) {
        let low = value == 0 ? 0 : 256-table[offset+value-1]
        encode(UInt32(low),UInt32(256-table[offset+value]),total: 256)
    }

    mutating func silkPulses(_ input: [Int], type: Int, offset: Int) {
        typealias T = SILKTables
        var pulses = input
        pulses += repeatElement(0,count: (16-input.count%16)%16)
        let n = pulses.count/16, limits = [8,10,12,16]
        var totals = [Int](), shifts = [Int](), trees = [[[Int]]]()
        for block in 0..<n {
            var leaves = pulses[16*block..<16*(block+1)].map(abs), shift = 0
            while true {
                var tree = [leaves], fits = true
                for limit in limits {
                    let row = tree.last!
                    let sums = stride(from: 0,to: row.count,by: 2).map { row[$0]+row[$0+1] }
                    if sums.contains(where: { $0 > limit }) { fits = false; break }
                    tree.append(sums)
                }
                if fits { trees.append(tree); totals.append(tree[4][0]); shifts.append(shift); break }
                leaves = leaves.map { $0 >> 1 }; shift += 1
            }
        }
        let level = (0..<9).min { a,b in
            func cost(_ j: Int) -> Int {
                var result = T.rate_levels_BITS_Q5[(type >> 1)*9+j]
                for k in 0..<n { result += T.pulses_per_block_BITS_Q5[j*18+(shifts[k] > 0 ? 17 : totals[k])] }
                return result
            }
            return cost(a) < cost(b)
        }!
        silkSymbol(level,T.rate_levels_iCDF,offset: (type >> 1)*9)
        for i in 0..<n {
            if shifts[i] == 0 { silkSymbol(totals[i],T.pulses_per_block_iCDF,offset: 18*level) }
            else {
                silkSymbol(17,T.pulses_per_block_iCDF,offset: 18*level)
                for _ in 1..<shifts[i] { silkSymbol(17,T.pulses_per_block_iCDF,offset: 162) }
                silkSymbol(totals[i],T.pulses_per_block_iCDF,offset: 162)
            }
        }
        let tables = [T.shell_code_table0,T.shell_code_table1,T.shell_code_table2,T.shell_code_table3]
        for tree in trees {
            func write(_ depth: Int, _ index: Int) {
                let total = tree[depth][index]
                if depth == 0 || total == 0 { return }
                silkSymbol(tree[depth-1][2*index],tables[depth-1],offset: T.shell_code_table_offsets[total])
                write(depth-1,index*2); write(depth-1,index*2+1)
            }
            write(4,0)
        }
        for i in pulses.indices {
            let shift = shifts[i/16], value = abs(pulses[i])
            for bit in (0..<shift).reversed() { silkSymbol((value >> bit)&1,T.lsb_iCDF) }
        }
        for i in pulses.indices where pulses[i] != 0 {
            let p = T.sign_iCDF[7*(offset+2*type)+min(6,totals[i/16])]
            silkSymbol(pulses[i] < 0 ? 0 : 1,[p,0])
        }
    }
}
