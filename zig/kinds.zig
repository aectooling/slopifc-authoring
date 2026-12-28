//! IFC4 classes and their enumeration spellings. Doors and windows use the
//! operation or partitioning enumeration for the role.
const std = @import("std");
const Text = []const u8;
pub const Kind = struct {
    name: Text,
    class: Text,
    roles: Text,
    form: enum { part, aggregate, both } = .part,
    pub fn accepts(k: Kind, aggregate: bool) bool {
        return k.form == .both or (k.form == .aggregate) == aggregate;
    }
    pub fn role(k: Kind, input: ?Text) Text {
        const word = input orelse return "NOTDEFINED";
        var it = std.mem.tokenizeScalar(u8, k.roles, ' ');
        while (it.next()) |token| if (matches(word, token)) return token;
        return if (matches(word, "NOTDEFINED")) "NOTDEFINED" else "USERDEFINED";
    }
};
fn matches(a: Text, b: Text) bool {
    var i: usize = 0;
    for (a) |c| {
        if (c == '_') continue;
        while (i < b.len and b[i] == '_') i += 1;
        if (i >= b.len or std.ascii.toUpper(c) != b[i]) return false;
        i += 1;
    }
    return i == b.len;
}
// IFC4 via IfcOpenShell schema_by_name("IFC4"), excluding USERDEFINED and NOTDEFINED.
pub const table = [_]Kind{
    .{ .name = "actuator", .class = "IfcActuator", .roles = "ELECTRICACTUATOR HANDOPERATEDACTUATOR HYDRAULICACTUATOR PNEUMATICACTUATOR THERMOSTATICACTUATOR", .form = .both },
    .{ .name = "air_terminal", .class = "IfcAirTerminal", .roles = "DIFFUSER GRILLE LOUVRE REGISTER", .form = .both },
    .{ .name = "air_terminal_box", .class = "IfcAirTerminalBox", .roles = "CONSTANTFLOW VARIABLEFLOWPRESSUREDEPENDANT VARIABLEFLOWPRESSUREINDEPENDANT", .form = .both },
    .{ .name = "air_to_air_heat_recovery", .class = "IfcAirToAirHeatRecovery", .roles = "FIXEDPLATECOUNTERFLOWEXCHANGER FIXEDPLATECROSSFLOWEXCHANGER FIXEDPLATEPARALLELFLOWEXCHANGER ROTARYWHEEL RUNAROUNDCOILLOOP HEATPIPE TWINTOWERENTHALPYRECOVERYLOOPS THERMOSIPHONSEALEDTUBEHEATEXCHANGERS THERMOSIPHONCOILTYPEHEATEXCHANGERS", .form = .both },
    .{ .name = "alarm", .class = "IfcAlarm", .roles = "BELL BREAKGLASSBUTTON LIGHT MANUALPULLBOX SIREN WHISTLE", .form = .both },
    .{ .name = "assembly", .class = "IfcElementAssembly", .roles = "ACCESSORY_ASSEMBLY ARCH BEAM_GRID BRACED_FRAME GIRDER REINFORCEMENT_UNIT RIGID_FRAME SLAB_FIELD TRUSS", .form = .aggregate },
    .{ .name = "audio_visual_appliance", .class = "IfcAudioVisualAppliance", .roles = "AMPLIFIER CAMERA DISPLAY MICROPHONE PLAYER PROJECTOR RECEIVER SPEAKER SWITCHER TELEPHONE TUNER", .form = .both },
    .{ .name = "beam", .class = "IfcBeam", .roles = "BEAM JOIST HOLLOWCORE LINTEL SPANDREL T_BEAM" },
    .{ .name = "boiler", .class = "IfcBoiler", .roles = "WATER STEAM", .form = .both },
    .{ .name = "building_element_part", .class = "IfcBuildingElementPart", .roles = "INSULATION PRECASTPANEL" },
    .{ .name = "building_element_proxy", .class = "IfcBuildingElementProxy", .roles = "COMPLEX ELEMENT PARTIAL PROVISIONFORVOID PROVISIONFORSPACE", .form = .both },
    .{ .name = "burner", .class = "IfcBurner", .roles = "", .form = .both },
    .{ .name = "cable_carrier_fitting", .class = "IfcCableCarrierFitting", .roles = "BEND CROSS REDUCER TEE", .form = .both },
    .{ .name = "cable_carrier_segment", .class = "IfcCableCarrierSegment", .roles = "CABLELADDERSEGMENT CABLETRAYSEGMENT CABLETRUNKINGSEGMENT CONDUITSEGMENT", .form = .both },
    .{ .name = "cable_fitting", .class = "IfcCableFitting", .roles = "CONNECTOR ENTRY EXIT JUNCTION TRANSITION", .form = .both },
    .{ .name = "cable_segment", .class = "IfcCableSegment", .roles = "BUSBARSEGMENT CABLESEGMENT CONDUCTORSEGMENT CORESEGMENT", .form = .both },
    .{ .name = "chiller", .class = "IfcChiller", .roles = "AIRCOOLED WATERCOOLED HEATRECOVERY", .form = .both },
    .{ .name = "chimney", .class = "IfcChimney", .roles = "" },
    .{ .name = "civil_element", .class = "IfcCivilElement", .roles = "" },
    .{ .name = "coil", .class = "IfcCoil", .roles = "DXCOOLINGCOIL ELECTRICHEATINGCOIL GASHEATINGCOIL HYDRONICCOIL STEAMHEATINGCOIL WATERCOOLINGCOIL WATERHEATINGCOIL", .form = .both },
    .{ .name = "column", .class = "IfcColumn", .roles = "COLUMN PILASTER" },
    .{ .name = "communications_appliance", .class = "IfcCommunicationsAppliance", .roles = "ANTENNA COMPUTER FAX GATEWAY MODEM NETWORKAPPLIANCE NETWORKBRIDGE NETWORKHUB PRINTER REPEATER ROUTER SCANNER", .form = .both },
    .{ .name = "compressor", .class = "IfcCompressor", .roles = "DYNAMIC RECIPROCATING ROTARY SCROLL TROCHOIDAL SINGLESTAGE BOOSTER OPENTYPE HERMETIC SEMIHERMETIC WELDEDSHELLHERMETIC ROLLINGPISTON ROTARYVANE SINGLESCREW TWINSCREW", .form = .both },
    .{ .name = "condenser", .class = "IfcCondenser", .roles = "AIRCOOLED EVAPORATIVECOOLED WATERCOOLED WATERCOOLEDBRAZEDPLATE WATERCOOLEDSHELLCOIL WATERCOOLEDSHELLTUBE WATERCOOLEDTUBEINTUBE", .form = .both },
    .{ .name = "controller", .class = "IfcController", .roles = "FLOATING PROGRAMMABLE PROPORTIONAL MULTIPOSITION TWOPOSITION", .form = .both },
    .{ .name = "cooled_beam", .class = "IfcCooledBeam", .roles = "ACTIVE PASSIVE", .form = .both },
    .{ .name = "cooling_tower", .class = "IfcCoolingTower", .roles = "NATURALDRAFT MECHANICALINDUCEDDRAFT MECHANICALFORCEDDRAFT", .form = .both },
    .{ .name = "covering", .class = "IfcCovering", .roles = "CEILING FLOORING CLADDING ROOFING MOLDING SKIRTINGBOARD INSULATION MEMBRANE SLEEVING WRAPPING" },
    .{ .name = "curtain_wall", .class = "IfcCurtainWall", .roles = "", .form = .aggregate },
    .{ .name = "damper", .class = "IfcDamper", .roles = "BACKDRAFTDAMPER BALANCINGDAMPER BLASTDAMPER CONTROLDAMPER FIREDAMPER FIRESMOKEDAMPER FUMEHOODEXHAUST GRAVITYDAMPER GRAVITYRELIEFDAMPER RELIEFDAMPER SMOKEDAMPER", .form = .both },
    .{ .name = "discrete_accessory", .class = "IfcDiscreteAccessory", .roles = "ANCHORPLATE BRACKET SHOE" },
    .{ .name = "distribution_chamber_element", .class = "IfcDistributionChamberElement", .roles = "FORMEDDUCT INSPECTIONCHAMBER INSPECTIONPIT MANHOLE METERCHAMBER SUMP TRENCH VALVECHAMBER", .form = .both },
    .{ .name = "door", .class = "IfcDoor", .roles = "SINGLE_SWING_LEFT SINGLE_SWING_RIGHT DOUBLE_DOOR_SINGLE_SWING DOUBLE_DOOR_SINGLE_SWING_OPPOSITE_LEFT DOUBLE_DOOR_SINGLE_SWING_OPPOSITE_RIGHT DOUBLE_SWING_LEFT DOUBLE_SWING_RIGHT DOUBLE_DOOR_DOUBLE_SWING SLIDING_TO_LEFT SLIDING_TO_RIGHT DOUBLE_DOOR_SLIDING FOLDING_TO_LEFT FOLDING_TO_RIGHT DOUBLE_DOOR_FOLDING REVOLVING ROLLINGUP SWING_FIXED_LEFT SWING_FIXED_RIGHT", .form = .aggregate },
    .{ .name = "duct_fitting", .class = "IfcDuctFitting", .roles = "BEND CONNECTOR ENTRY EXIT JUNCTION OBSTRUCTION TRANSITION", .form = .both },
    .{ .name = "duct_segment", .class = "IfcDuctSegment", .roles = "RIGIDSEGMENT FLEXIBLESEGMENT", .form = .both },
    .{ .name = "duct_silencer", .class = "IfcDuctSilencer", .roles = "FLATOVAL RECTANGULAR ROUND", .form = .both },
    .{ .name = "electric_appliance", .class = "IfcElectricAppliance", .roles = "DISHWASHER ELECTRICCOOKER FREESTANDINGELECTRICHEATER FREESTANDINGFAN FREESTANDINGWATERHEATER FREESTANDINGWATERCOOLER FREEZER FRIDGE_FREEZER HANDDRYER KITCHENMACHINE MICROWAVE PHOTOCOPIER REFRIGERATOR TUMBLEDRYER VENDINGMACHINE WASHINGMACHINE", .form = .both },
    .{ .name = "electric_distribution_board", .class = "IfcElectricDistributionBoard", .roles = "CONSUMERUNIT DISTRIBUTIONBOARD MOTORCONTROLCENTRE SWITCHBOARD", .form = .both },
    .{ .name = "electric_flow_storage_device", .class = "IfcElectricFlowStorageDevice", .roles = "BATTERY CAPACITORBANK HARMONICFILTER INDUCTORBANK UPS", .form = .both },
    .{ .name = "electric_generator", .class = "IfcElectricGenerator", .roles = "CHP ENGINEGENERATOR STANDALONE", .form = .both },
    .{ .name = "electric_motor", .class = "IfcElectricMotor", .roles = "DC INDUCTION POLYPHASE RELUCTANCESYNCHRONOUS SYNCHRONOUS", .form = .both },
    .{ .name = "electric_time_control", .class = "IfcElectricTimeControl", .roles = "TIMECLOCK TIMEDELAY RELAY", .form = .both },
    .{ .name = "engine", .class = "IfcEngine", .roles = "EXTERNALCOMBUSTION INTERNALCOMBUSTION", .form = .both },
    .{ .name = "evaporative_cooler", .class = "IfcEvaporativeCooler", .roles = "DIRECTEVAPORATIVERANDOMMEDIAAIRCOOLER DIRECTEVAPORATIVERIGIDMEDIAAIRCOOLER DIRECTEVAPORATIVESLINGERSPACKAGEDAIRCOOLER DIRECTEVAPORATIVEPACKAGEDROTARYAIRCOOLER DIRECTEVAPORATIVEAIRWASHER INDIRECTEVAPORATIVEPACKAGEAIRCOOLER INDIRECTEVAPORATIVEWETCOIL INDIRECTEVAPORATIVECOOLINGTOWERORCOILCOOLER INDIRECTDIRECTCOMBINATION", .form = .both },
    .{ .name = "evaporator", .class = "IfcEvaporator", .roles = "DIRECTEXPANSION DIRECTEXPANSIONSHELLANDTUBE DIRECTEXPANSIONTUBEINTUBE DIRECTEXPANSIONBRAZEDPLATE FLOODEDSHELLANDTUBE SHELLANDCOIL", .form = .both },
    .{ .name = "fan", .class = "IfcFan", .roles = "CENTRIFUGALFORWARDCURVED CENTRIFUGALRADIAL CENTRIFUGALBACKWARDINCLINEDCURVED CENTRIFUGALAIRFOIL TUBEAXIAL VANEAXIAL PROPELLORAXIAL", .form = .both },
    .{ .name = "fastener", .class = "IfcMechanicalFastener", .roles = "ANCHORBOLT BOLT DOWEL NAIL NAILPLATE RIVET SCREW SHEARCONNECTOR STAPLE STUDSHEARCONNECTOR" },
    .{ .name = "filter", .class = "IfcFilter", .roles = "AIRPARTICLEFILTER COMPRESSEDAIRFILTER ODORFILTER OILFILTER STRAINER WATERFILTER", .form = .both },
    .{ .name = "fire_suppression_terminal", .class = "IfcFireSuppressionTerminal", .roles = "BREECHINGINLET FIREHYDRANT HOSEREEL SPRINKLER SPRINKLERDEFLECTOR", .form = .both },
    .{ .name = "flow_instrument", .class = "IfcFlowInstrument", .roles = "PRESSUREGAUGE THERMOMETER AMMETER FREQUENCYMETER POWERFACTORMETER PHASEANGLEMETER VOLTMETER_PEAK VOLTMETER_RMS", .form = .both },
    .{ .name = "flow_meter", .class = "IfcFlowMeter", .roles = "ENERGYMETER GASMETER OILMETER WATERMETER", .form = .both },
    .{ .name = "footing", .class = "IfcFooting", .roles = "CAISSON_FOUNDATION FOOTING_BEAM PAD_FOOTING PILE_CAP STRIP_FOOTING" },
    .{ .name = "furniture", .class = "IfcFurniture", .roles = "CHAIR TABLE DESK BED FILECABINET SHELF SOFA", .form = .both },
    .{ .name = "geographic_element", .class = "IfcGeographicElement", .roles = "TERRAIN" },
    .{ .name = "heat_exchanger", .class = "IfcHeatExchanger", .roles = "PLATE SHELLANDTUBE", .form = .both },
    .{ .name = "humidifier", .class = "IfcHumidifier", .roles = "STEAMINJECTION ADIABATICAIRWASHER ADIABATICPAN ADIABATICWETTEDELEMENT ADIABATICATOMIZING ADIABATICULTRASONIC ADIABATICRIGIDMEDIA ADIABATICCOMPRESSEDAIRNOZZLE ASSISTEDELECTRIC ASSISTEDNATURALGAS ASSISTEDPROPANE ASSISTEDBUTANE ASSISTEDSTEAM", .form = .both },
    .{ .name = "interceptor", .class = "IfcInterceptor", .roles = "CYCLONIC GREASE OIL PETROL", .form = .both },
    .{ .name = "junction_box", .class = "IfcJunctionBox", .roles = "DATA POWER", .form = .both },
    .{ .name = "lamp", .class = "IfcLamp", .roles = "COMPACTFLUORESCENT FLUORESCENT HALOGEN HIGHPRESSUREMERCURY HIGHPRESSURESODIUM LED METALHALIDE OLED TUNGSTENFILAMENT", .form = .both },
    .{ .name = "light_fixture", .class = "IfcLightFixture", .roles = "POINTSOURCE DIRECTIONSOURCE SECURITYLIGHTING", .form = .both },
    .{ .name = "medical_device", .class = "IfcMedicalDevice", .roles = "AIRSTATION FEEDAIRUNIT OXYGENGENERATOR OXYGENPLANT VACUUMSTATION", .form = .both },
    .{ .name = "member", .class = "IfcMember", .roles = "BRACE CHORD COLLAR MEMBER MULLION PLATE POST PURLIN RAFTER STRINGER STRUT STUD" },
    .{ .name = "motor_connection", .class = "IfcMotorConnection", .roles = "BELTDRIVE COUPLING DIRECTDRIVE", .form = .both },
    .{ .name = "outlet", .class = "IfcOutlet", .roles = "AUDIOVISUALOUTLET COMMUNICATIONSOUTLET POWEROUTLET DATAOUTLET TELEPHONEOUTLET", .form = .both },
    .{ .name = "pile", .class = "IfcPile", .roles = "BORED DRIVEN JETGROUTING COHESION FRICTION SUPPORT" },
    .{ .name = "pipe_fitting", .class = "IfcPipeFitting", .roles = "BEND CONNECTOR ENTRY EXIT JUNCTION OBSTRUCTION TRANSITION", .form = .both },
    .{ .name = "pipe_segment", .class = "IfcPipeSegment", .roles = "CULVERT FLEXIBLESEGMENT RIGIDSEGMENT GUTTER SPOOL", .form = .both },
    .{ .name = "plate", .class = "IfcPlate", .roles = "CURTAIN_PANEL SHEET" },
    .{ .name = "protective_device", .class = "IfcProtectiveDevice", .roles = "CIRCUITBREAKER EARTHLEAKAGECIRCUITBREAKER EARTHINGSWITCH FUSEDISCONNECTOR RESIDUALCURRENTCIRCUITBREAKER RESIDUALCURRENTSWITCH VARISTOR", .form = .both },
    .{ .name = "protective_device_tripping_unit", .class = "IfcProtectiveDeviceTrippingUnit", .roles = "ELECTRONIC ELECTROMAGNETIC RESIDUALCURRENT THERMAL", .form = .both },
    .{ .name = "pump", .class = "IfcPump", .roles = "CIRCULATOR ENDSUCTION SPLITCASE SUBMERSIBLEPUMP SUMPPUMP VERTICALINLINE VERTICALTURBINE", .form = .both },
    .{ .name = "railing", .class = "IfcRailing", .roles = "HANDRAIL GUARDRAIL BALUSTRADE", .form = .both },
    .{ .name = "ramp", .class = "IfcRamp", .roles = "STRAIGHT_RUN_RAMP TWO_STRAIGHT_RUN_RAMP QUARTER_TURN_RAMP TWO_QUARTER_TURN_RAMP HALF_TURN_RAMP SPIRAL_RAMP", .form = .both },
    .{ .name = "ramp_flight", .class = "IfcRampFlight", .roles = "STRAIGHT SPIRAL" },
    .{ .name = "reinforcing_bar", .class = "IfcReinforcingBar", .roles = "ANCHORING EDGE LIGATURE MAIN PUNCHING RING SHEAR STUD" },
    .{ .name = "reinforcing_mesh", .class = "IfcReinforcingMesh", .roles = "" },
    .{ .name = "roof", .class = "IfcRoof", .roles = "FLAT_ROOF SHED_ROOF GABLE_ROOF HIP_ROOF HIPPED_GABLE_ROOF GAMBREL_ROOF MANSARD_ROOF BARREL_ROOF RAINBOW_ROOF BUTTERFLY_ROOF PAVILION_ROOF DOME_ROOF FREEFORM", .form = .aggregate },
    .{ .name = "sanitary_terminal", .class = "IfcSanitaryTerminal", .roles = "BATH BIDET CISTERN SHOWER SINK SANITARYFOUNTAIN TOILETPAN URINAL WASHHANDBASIN WCSEAT", .form = .both },
    .{ .name = "sensor", .class = "IfcSensor", .roles = "COSENSOR CO2SENSOR CONDUCTANCESENSOR CONTACTSENSOR FIRESENSOR FLOWSENSOR FROSTSENSOR GASSENSOR HEATSENSOR HUMIDITYSENSOR IDENTIFIERSENSOR IONCONCENTRATIONSENSOR LEVELSENSOR LIGHTSENSOR MOISTURESENSOR MOVEMENTSENSOR PHSENSOR PRESSURESENSOR RADIATIONSENSOR RADIOACTIVITYSENSOR SMOKESENSOR SOUNDSENSOR TEMPERATURESENSOR WINDSENSOR", .form = .both },
    .{ .name = "shading_device", .class = "IfcShadingDevice", .roles = "JALOUSIE SHUTTER AWNING", .form = .both },
    .{ .name = "slab", .class = "IfcSlab", .roles = "FLOOR ROOF LANDING BASESLAB" },
    .{ .name = "solar_device", .class = "IfcSolarDevice", .roles = "SOLARCOLLECTOR SOLARPANEL", .form = .both },
    .{ .name = "space_heater", .class = "IfcSpaceHeater", .roles = "CONVECTOR RADIATOR", .form = .both },
    .{ .name = "stack_terminal", .class = "IfcStackTerminal", .roles = "BIRDCAGE COWL RAINWATERHOPPER", .form = .both },
    .{ .name = "stair", .class = "IfcStair", .roles = "STRAIGHT_RUN_STAIR TWO_STRAIGHT_RUN_STAIR QUARTER_WINDING_STAIR QUARTER_TURN_STAIR HALF_WINDING_STAIR HALF_TURN_STAIR TWO_QUARTER_WINDING_STAIR TWO_QUARTER_TURN_STAIR THREE_QUARTER_WINDING_STAIR THREE_QUARTER_TURN_STAIR SPIRAL_STAIR DOUBLE_RETURN_STAIR CURVED_RUN_STAIR TWO_CURVED_RUN_STAIR", .form = .aggregate },
    .{ .name = "stair_flight", .class = "IfcStairFlight", .roles = "STRAIGHT WINDER SPIRAL CURVED FREEFORM" },
    .{ .name = "switching_device", .class = "IfcSwitchingDevice", .roles = "CONTACTOR DIMMERSWITCH EMERGENCYSTOP KEYPAD MOMENTARYSWITCH SELECTORSWITCH STARTER SWITCHDISCONNECTOR TOGGLESWITCH", .form = .both },
    .{ .name = "system_furniture_element", .class = "IfcSystemFurnitureElement", .roles = "PANEL WORKSURFACE", .form = .both },
    .{ .name = "tank", .class = "IfcTank", .roles = "BASIN BREAKPRESSURE EXPANSION FEEDANDEXPANSION PRESSUREVESSEL STORAGE VESSEL", .form = .both },
    .{ .name = "tendon", .class = "IfcTendon", .roles = "BAR COATED STRAND WIRE" },
    .{ .name = "tendon_anchor", .class = "IfcTendonAnchor", .roles = "COUPLER FIXED_END TENSIONING_END" },
    .{ .name = "transformer", .class = "IfcTransformer", .roles = "CURRENT FREQUENCY INVERTER RECTIFIER VOLTAGE", .form = .both },
    .{ .name = "transport_element", .class = "IfcTransportElement", .roles = "ELEVATOR ESCALATOR MOVINGWALKWAY CRANEWAY LIFTINGGEAR", .form = .both },
    .{ .name = "tube_bundle", .class = "IfcTubeBundle", .roles = "FINNED", .form = .both },
    .{ .name = "unitary_control_element", .class = "IfcUnitaryControlElement", .roles = "ALARMPANEL CONTROLPANEL GASDETECTIONPANEL INDICATORPANEL MIMICPANEL HUMIDISTAT THERMOSTAT WEATHERSTATION", .form = .both },
    .{ .name = "unitary_equipment", .class = "IfcUnitaryEquipment", .roles = "AIRHANDLER AIRCONDITIONINGUNIT DEHUMIDIFIER SPLITSYSTEM ROOFTOPUNIT", .form = .both },
    .{ .name = "valve", .class = "IfcValve", .roles = "AIRRELEASE ANTIVACUUM CHANGEOVER CHECK COMMISSIONING DIVERTING DRAWOFFCOCK DOUBLECHECK DOUBLEREGULATING FAUCET FLUSHING GASCOCK GASTAP ISOLATING MIXING PRESSUREREDUCING PRESSURERELIEF REGULATING SAFETYCUTOFF STEAMTRAP STOPCOCK", .form = .both },
    .{ .name = "vibration_isolator", .class = "IfcVibrationIsolator", .roles = "COMPRESSION SPRING" },
    .{ .name = "waste_terminal", .class = "IfcWasteTerminal", .roles = "FLOORTRAP FLOORWASTE GULLYSUMP GULLYTRAP ROOFDRAIN WASTEDISPOSALUNIT WASTETRAP", .form = .both },
    .{ .name = "window", .class = "IfcWindow", .roles = "SINGLE_PANEL DOUBLE_PANEL_VERTICAL DOUBLE_PANEL_HORIZONTAL TRIPLE_PANEL_VERTICAL TRIPLE_PANEL_BOTTOM TRIPLE_PANEL_TOP TRIPLE_PANEL_LEFT TRIPLE_PANEL_RIGHT TRIPLE_PANEL_HORIZONTAL", .form = .aggregate },
};
/// IfcDistributionSystemEnum, matched like a role.
pub const system = Kind{ .name = "system", .class = "IfcDistributionSystem", .roles = "AIRCONDITIONING AUDIOVISUAL CHEMICAL CHILLEDWATER COMMUNICATION COMPRESSEDAIR CONDENSERWATER CONTROL CONVEYING DATA DISPOSAL DOMESTICCOLDWATER DOMESTICHOTWATER DRAINAGE EARTHING ELECTRICAL ELECTROACOUSTIC EXHAUST FIREPROTECTION FUEL GAS HAZARDOUS HEATING LIGHTING LIGHTNINGPROTECTION MUNICIPALSOLIDWASTE OIL OPERATIONAL POWERGENERATION RAINWATER REFRIGERATION SECURITY SEWAGE SIGNAL STORMWATER TELEPHONE TV VACUUM VENT VENTILATION WASTEWATER WATERSUPPLY" };
fn among(class: Text, names: Text) bool {
    var it = std.mem.tokenizeScalar(u8, names, ' ');
    while (it.next()) |name| if (std.mem.eql(u8, class[3..], name)) return true;
    return false;
}
/// What a distribution element carries. Equipment takes any of them.
pub const Medium = enum { any, duct, pipe, cable, carrier };
/// Null for a class that is no distribution element and has no ports.
pub fn medium(class: Text) ?Medium {
    for (table) |k| {
        if (!std.mem.eql(u8, k.class, class)) continue;
        if (k.form != .both or among(class, "BuildingElementProxy Furniture Railing Ramp ShadingDevice SystemFurnitureElement TransportElement")) return null;
        if (among(class, "DuctSegment DuctFitting DuctSilencer Damper AirTerminal AirTerminalBox")) return .duct;
        if (among(class, "PipeSegment PipeFitting Valve FireSuppressionTerminal SanitaryTerminal WasteTerminal StackTerminal")) return .pipe;
        if (among(class, "CableSegment CableFitting")) return .cable;
        if (among(class, "CableCarrierSegment CableCarrierFitting")) return .carrier;
        return .any;
    }
    return null;
}
/// The IFC4 property set that holds Status for a class, or null where the standard has none.
pub fn statusSet(a: std.mem.Allocator, class: Text) !?Text {
    if (among(class, "GeographicElement Space SystemFurnitureElement OpeningElement")) return null;
    if (among(class, "BuildingElementPart DiscreteAccessory MechanicalFastener")) return "Pset_ElementComponentCommon";
    const typed = (medium(class) != null and !among(class, "DistributionChamberElement")) or among(class, "Furniture VibrationIsolator");
    return try std.fmt.allocPrint(a, "Pset_{s}{s}Common", .{ class[3..], if (typed) "Type" else "" });
}
pub fn find(name: Text, aggregate: bool) ?Kind {
    for (table) |k| if (k.accepts(aggregate) and std.mem.eql(u8, name, k.name)) return k;
    return null;
}
