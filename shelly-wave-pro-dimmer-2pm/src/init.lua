local capabilities = require "st.capabilities"
local ZwaveDriver = require "st.zwave.driver"
local defaults = require "st.zwave.defaults"
local Configuration = (require "st.zwave.CommandClass.Configuration")({ version = 4 })
local SwitchMultilevel = (require "st.zwave.CommandClass.SwitchMultilevel")({ version = 4 })
local Meter = (require "st.zwave.CommandClass.Meter")({ version = 3 })
local log = require "log"

-- Mappa completa dei parametri ufficiali Shelly Wave Pro Dimmer 2PM
-- Tutti i parametri Configuration vengono inviati al Root (Endpoint 0)
local PREFERENCE_MAP = {
  sw1Type      = { parameter_number = 1,   size = 1 },
  sw2Type      = { parameter_number = 2,   size = 1 },
  sw3Type      = { parameter_number = 3,   size = 1 },
  sw4Type      = { parameter_number = 4,   size = 1 },
  sw1Detach    = { parameter_number = 7,   size = 1 },
  sw2Detach    = { parameter_number = 8,   size = 1 },
  sw3Detach    = { parameter_number = 9,   size = 1 },
  sw4Detach    = { parameter_number = 10,  size = 1 },
  restoreO1    = { parameter_number = 17,  size = 1 },
  restoreO2    = { parameter_number = 18,  size = 1 },
  autoOffO1    = { parameter_number = 19,  size = 2 },
  autoOnO1     = { parameter_number = 20,  size = 2 },
  autoOffO2    = { parameter_number = 21,  size = 2 },
  autoOnO2     = { parameter_number = 22,  size = 2 },
  timerUnitO1  = { parameter_number = 25,  size = 1 },
  timerUnitO2  = { parameter_number = 26,  size = 1 },
  powerRepO1   = { parameter_number = 36,  size = 1 },
  powerRepO2   = { parameter_number = 37,  size = 1 },
  minTimeRepO1 = { parameter_number = 39,  size = 1 },
  minTimeRepO2 = { parameter_number = 40,  size = 1 },
  calibrateO1  = { parameter_number = 78,  size = 1, trigger_only = true },
  calibrateO2  = { parameter_number = 89,  size = 1, trigger_only = true },
  remoteReboot = { parameter_number = 117, size = 1, trigger_only = true },
  swInclusion  = { parameter_number = 118, size = 1 },
  maxDimO1     = { parameter_number = 121, size = 1 },
  maxDimO2     = { parameter_number = 122, size = 1 },
  minDimO1     = { parameter_number = 123, size = 1 },
  minDimO2     = { parameter_number = 124, size = 1 },
  dimTimeO1    = { parameter_number = 125, size = 1 },
  dimTimeO2    = { parameter_number = 126, size = 1 },
  fadeRateO1   = { parameter_number = 127, size = 1 },
  fadeRateO2   = { parameter_number = 128, size = 1 },
  minToggleO1  = { parameter_number = 129, size = 1 },
  minToggleO2  = { parameter_number = 130, size = 1 },
  sw12Dual     = { parameter_number = 131, size = 1 },
  sw34Dual     = { parameter_number = 132, size = 1 },
}

local function component_to_endpoint(device, component_id)
  if component_id == "dimmer2" then
    return { 2 }
  else
    return { 1 }
  end
end

local function endpoint_to_component(device, ep)
  if ep == 2 then
    return "dimmer2"
  else
    return "main"
  end
end

local function device_init(driver, device)
  device:set_component_to_endpoint_fn(component_to_endpoint)
  device:set_endpoint_to_component_fn(endpoint_to_component)
end

local function do_refresh(driver, device)
  for _, ep in ipairs({ 1, 2 }) do
    local comp = endpoint_to_component(device, ep)
    device:send_to_component(SwitchMultilevel:Get({}), comp)
    device:send_to_component(Meter:Get({ scale = Meter.scale.electric_meter.WATTS }), comp)
    device:send_to_component(Meter:Get({ scale = Meter.scale.electric_meter.KILOWATT_HOURS }), comp)
  end
end

local function info_changed(driver, device, event, args)
  if not args.old_st_store or not args.old_st_store.preferences then
    return
  end

  for id, value in pairs(device.preferences) do
    local old_value = args.old_st_store.preferences[id]
    if old_value ~= value and PREFERENCE_MAP[id] then
      local param = PREFERENCE_MAP[id]
      local num_value = tonumber(value)

      -- Per Calibrazione e Reboot inviamo il comando solo quando viene selezionato "1"
      if param.trigger_only and num_value ~= 1 then
        log.info("Parametro trigger reimpostato su Inattivo: " .. id)
      else
        device:send(Configuration:Set({
          parameter_number = param.parameter_number,
          size = param.size,
          configuration_value = num_value
        }))
        log.info(string.format("Inviato Par %d = %d (size %d byte)", param.parameter_number, num_value, param.size))
      end
    end
  end
end

local driver_template = {
  supported_capabilities = {
    capabilities.switch,
    capabilities.switchLevel,
    capabilities.powerMeter,
    capabilities.energyMeter,
    capabilities.refresh,
  },
  lifecycle_handlers = {
    init = device_init,
    infoChanged = info_changed,
    doConfigure = do_refresh,
  },
  capability_handlers = {
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = do_refresh,
    },
  },
}

defaults.register_for_default_handlers(driver_template, driver_template.supported_capabilities)
local shelly_driver = ZwaveDriver("shelly-wave-pro-dimmer-2pm", driver_template)
shelly_driver:run()