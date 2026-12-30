import Foundation

// MARK: - Данные одного замера

struct CoreSample: Identifiable {
    let id: Int          // логический номер ядра
    let isP: Bool
    var usage: Double    // 0...1
    var mhz: Double?     // средняя частота, пока ядро работало
}

struct Snapshot {
    var time = Date()
    var cores: [CoreSample] = []
    var cpuTotal = 0.0
    var cpuP = 0.0
    var cpuE = 0.0
    var freqP: Double?
    var freqE: Double?
    var maxFreqP: Double?
    var maxFreqE: Double?
    var temps: [TempReading] = []
    var tempCPU: Double?
    var tempGPU: Double?
    var tempSoC: Double?       // самая горячая точка чипа
    var tempBattery: Double?
    var tempSSD: Double?
    var powerSystem: Double?
    var powerBattery: Double?
    var powerAdapter: Double?
    var powerSoC: Double?
    var powerCPU: Double?
    var fanCount: Int?
    var smcAvailable = false
    var frequencyAvailable = false
    var hasCPULoad = false
    var powerGPU: Double?
    var rails: [RailReading] = []
    var fans: [FanReading] = []
    var gpu = GPUSample()
    var gpuActive: Double?
    var mem = MemSample()
    var disk = DiskSample()
    var net = NetSample()
    var battery: BatterySample?
    var thermalLevel = 0
    var lowPower = false
}

enum Metric: Int, CaseIterable {
    case cpu, cpuP, cpuE, gpu, tempCPU, tempGPU, powerSystem, memUsed, netIn, netOut, diskRead, diskWrite
    case chip, pressure, pFrequency, eFrequency, batteryTemp, batteryCharge, capacity, discharge, cpuPower, gpuPower, freqGap, swapUsed
}

struct HistoryPoint: Identifiable {
    let id: Int
    let t: Date
    var values: [Double]   // по Metric.rawValue, NaN — нет данных

    subscript(metric: Metric) -> Double? {
        guard values.indices.contains(metric.rawValue) else { return nil }
        let v = values[metric.rawValue]
        return v.isNaN ? nil : v
    }
}
