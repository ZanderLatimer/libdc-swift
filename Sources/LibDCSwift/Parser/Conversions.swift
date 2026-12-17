import Foundation
import Clibdivecomputer

// Conversions from libdivecomputer's C types to this package's models.

extension DiveEvent {
    /// Converts an event reading, or returns `nil` for an event type with no
    /// meaning to a diver.
    init?(_ value: dc_sample_value_t) {
        let kind: Kind
        switch parser_sample_event_t(rawValue: value.event.type) {
        case SAMPLE_EVENT_DECOSTOP: kind = .decoStop
        case SAMPLE_EVENT_RBT: kind = .remainingBottomTime
        case SAMPLE_EVENT_ASCENT: kind = .ascent
        case SAMPLE_EVENT_CEILING: kind = .ceiling
        case SAMPLE_EVENT_WORKLOAD: kind = .workload
        case SAMPLE_EVENT_TRANSMITTER: kind = .transmitter
        case SAMPLE_EVENT_VIOLATION: kind = .violation
        case SAMPLE_EVENT_BOOKMARK: kind = .bookmark
        case SAMPLE_EVENT_SURFACE: kind = .surface
        case SAMPLE_EVENT_SAFETYSTOP, SAMPLE_EVENT_SAFETYSTOP_VOLUNTARY: kind = .safetyStop
        case SAMPLE_EVENT_SAFETYSTOP_MANDATORY: kind = .mandatorySafetyStop
        case SAMPLE_EVENT_GASCHANGE, SAMPLE_EVENT_GASCHANGE2: kind = .gasChange
        case SAMPLE_EVENT_DEEPSTOP: kind = .deepStop
        case SAMPLE_EVENT_CEILING_SAFETYSTOP: kind = .ceilingSafetyStop
        case SAMPLE_EVENT_FLOOR: kind = .floor
        case SAMPLE_EVENT_DIVETIME: kind = .diveTime
        case SAMPLE_EVENT_MAXDEPTH: kind = .maxDepth
        case SAMPLE_EVENT_OLF: kind = .oxygenLimit
        case SAMPLE_EVENT_PO2: kind = .po2
        case SAMPLE_EVENT_AIRTIME: kind = .airTime
        case SAMPLE_EVENT_RGBM: kind = .rgbm
        case SAMPLE_EVENT_HEADING: kind = .heading
        case SAMPLE_EVENT_TISSUELEVEL: kind = .tissueLevel
        default: return nil
        }

        let phase: Phase
        if value.event.flags & SAMPLE_FLAGS_BEGIN.rawValue != 0 {
            phase = .begin
        } else if value.event.flags & SAMPLE_FLAGS_END.rawValue != 0 {
            phase = .end
        } else {
            phase = .instant
        }

        self.init(kind, phase: phase, value: value.event.value)
    }
}

extension GasUsage {
    init(_ usage: dc_usage_t) {
        switch usage {
        case DC_USAGE_OXYGEN: self = .oxygen
        case DC_USAGE_DILUENT: self = .diluent
        case DC_USAGE_SIDEMOUNT: self = .sidemount
        default: self = .none
        }
    }
}

extension GasMix {
    init(_ mix: dc_gasmix_t) {
        self.init(helium: mix.helium, oxygen: mix.oxygen, nitrogen: mix.nitrogen, usage: GasUsage(mix.usage))
    }
}

extension dc_tank_t {
    /// A tank about which nothing is known.
    static var unknown: dc_tank_t {
        var tank = dc_tank_t()
        tank.gasmix = UInt32.max
        return tank
    }
}

private extension Double {
    /// The value, unless it is infinite or not a number. Some computers send
    /// floating-point figures, and damaged data can hold either.
    var finite: Double? { isFinite ? self : nil }
}

extension DiveData.Tank {
    /// libdivecomputer uses zero for a volume, rated pressure or pair of
    /// pressures it does not know, and an all-ones index for an unknown gas.
    /// A lone zero end pressure is kept, since a tank can be emptied.
    init(_ tank: dc_tank_t) {
        let hasPressures = tank.beginpressure != 0 || tank.endpressure != 0
        self.init(
            volume: tank.volume == 0 ? nil : tank.volume.finite,
            workingPressure: tank.workpressure == 0 ? nil : tank.workpressure.finite,
            beginPressure: hasPressures ? tank.beginpressure.finite : nil,
            endPressure: hasPressures ? tank.endpressure.finite : nil,
            gasMix: tank.gasmix == UInt32.max ? nil : Int(tank.gasmix),
            usage: GasUsage(tank.usage)
        )
    }
}

extension DiveData.Salinity {
    init(_ salinity: dc_salinity_t) {
        self.init(
            water: salinity.type == DC_WATER_SALT ? .salt : .fresh,
            density: salinity.density == 0 ? nil : salinity.density
        )
    }
}

extension DiveData.Location {
    /// Drivers report an altitude of zero when the computer does not record
    /// one.
    init(_ location: dc_location_t) {
        self.init(
            latitude: location.latitude,
            longitude: location.longitude,
            altitude: location.altitude == 0 ? nil : location.altitude
        )
    }
}

extension DiveData.DiveMode {
    init?(_ mode: dc_divemode_t) {
        switch mode {
        case DC_DIVEMODE_FREEDIVE: self = .freedive
        case DC_DIVEMODE_GAUGE: self = .gauge
        case DC_DIVEMODE_OC: self = .openCircuit
        case DC_DIVEMODE_CCR: self = .closedCircuit
        case DC_DIVEMODE_SCR: self = .semiClosedCircuit
        default: return nil
        }
    }
}

extension DiveData.DecoModel {
    /// Gradient factors only exist for Bühlmann, and libdivecomputer reports
    /// them both as zero when the computer does not give them.
    init(_ model: dc_decomodel_t) {
        let type: DecoType
        switch model.type {
        case DC_DECOMODEL_BUHLMANN: type = .buhlmann
        case DC_DECOMODEL_VPM: type = .vpm
        case DC_DECOMODEL_RGBM: type = .rgbm
        case DC_DECOMODEL_DCIEM: type = .dciem
        default: type = .none
        }

        let factors = model.params.gf
        let hasFactors = type == .buhlmann && (factors.low != 0 || factors.high != 0)
        self.init(
            type: type,
            conservatism: Int(model.conservatism),
            gfLow: hasFactors ? factors.low : nil,
            gfHigh: hasFactors ? factors.high : nil
        )
    }
}
