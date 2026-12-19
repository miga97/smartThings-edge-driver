local capabilities = require "st.capabilities"
local ZwaveDriver = require "st.zwave.driver"
local cc = require "st.zwave.CommandClass"
local Configuration = (require "st.zwave.CommandClass.Configuration")({ version = 4 })
local SwitchBinary = (require "st.zwave.CommandClass.SwitchBinary")({ version = 2 })
local Basic = (require "st.zwave.CommandClass.Basic")({ version = 2 })
local CentralScene = (require "st.zwave.CommandClass.CentralScene")({ version = 3 })
local Association = (require "st.zwave.CommandClass.Association")({ version = 2 })
local MultiChannelAssociation = (require "st.zwave.CommandClass.MultiChannelAssociation")({ version = 3 })
local log = require "log"

-- Mappa parametri Z-Wave (tutti inviati al Root / Endpoint 0)
local PREFERENCE_MAP = {
  sw1Type      = { parameter_number = 1,   size = 1 },
  sw2Type      = { parameter_number = 2,   size = 1 },
  sw3Type      = { parameter_number = 3,   size = 1 },
  sw4Type      = { parameter_number = 4,   size = 1 },
  ledIntensity = { parameter_number = 105, size = 1 },
}

-- Mappa componente -> preferenza inversione
local INVERT_PREF_MAP = {
  main   = "invertSw1",
  input2 = "invertSw2",
  input3 = "invertSw3",
  input4 = "invertSw4",
}

-- Mappa componente SmartThings -> Endpoint Z-Wave (SW1..SW4 = Ep 2..5)
local function component_to_endpoint(device, component_id)
  if component_id == "input2" then
    return { 3 }
  elseif component_id == "input3" then
    return { 4 }
  elseif component_id == "input4" then
    return { 5 }
  else
    return { 2 }
  end
end

-- Mappa Endpoint Z-Wave -> componente SmartThings
local function endpoint_to_component(device, ep)
  if ep == 2 then
    return "main"
  elseif ep == 3 then
    return "input2"
  elseif ep == 4 then
    return "input3"
  elseif ep == 5 then
    return "input4"
  end
  return nil
end

-- Emette lo stato del sensore (Aperto/Chiuso) tenendo conto dell'eventuale inversione
local function emit_contact_state(device, comp_id, is_on)
  local comp = device.profile.components[comp_id]
  if not comp then return end

  local invert_key = INVERT_PREF_MAP[comp_id]
  local inverted = (device.preferences[invert_key] == "1")

  local is_closed = is_on
  if inverted then
    is_closed = not is_on
  end

  if is_closed then
    device:emit_component_event(comp, capabilities.contactSensor.contact.closed())
  else
    device:emit_component_event(comp, capabilities.contactSensor.contact.open())
  end
end

-- Gestore SwitchBinary Report (da Endpoint 2, 3, 4, 5)
local function switch_binary_report_handler(driver, device, cmd)
  local ep = cmd.src_channel
  local comp_id = endpoint_to_component(device, ep)
  if not comp_id then
    log.debug("Ignorato SwitchBinary report da endpoint " .. tostring(ep))
    return
  end

  local val = cmd.args.current_value
  if val == nil then
    val = cmd.args.value
  end

  if val == 0xFE then
    log.warn("Stato UNKNOWN (0xFE) ricevuto da endpoint " .. tostring(ep))
    return
  end

  local is_on = (val == SwitchBinary.value.ON_ENABLE) or (val == 0xFF)
  emit_contact_state(device, comp_id, is_on)
end

-- Gestore Basic Report (fallback)
local function basic_report_handler(driver, device, cmd)
  local ep = cmd.src_channel
  local comp_id = endpoint_to_component(device, ep)
  if not comp_id then return end

  local val = cmd.args.current_value
  if val == nil then
    val = cmd.args.value
  end

  if val == 0xFE then return end

  local is_on = (val == 0xFF) or (type(val) == "number" and val > 0 and val < 0xFE)
  emit_contact_state(device, comp_id, is_on)
end

-- Gestore Central Scene (per pulsanti fisici: scene 1..4 -> SW1..SW4)
local function central_scene_handler(driver, device, cmd)
  local scene = cmd.args.scene_number
  local scene_to_comp = { [1] = "main", [2] = "input2", [3] = "input3", [4] = "input4" }
  local comp_id = scene_to_comp[scene]
  if not comp_id then return end

  local comp = device.profile.components[comp_id]
  if not comp then return end

  local attr = cmd.args.key_attributes
  if attr == CentralScene.key_attributes.KEY_PRESSED_1_TIME then
    device:emit_component_event(comp, capabilities.button.button.pushed({ state_change = true }))
  elseif attr == CentralScene.key_attributes.KEY_PRESSED_2_TIMES then
    device:emit_component_event(comp, capabilities.button.button.double({ state_change = true }))
  elseif attr == CentralScene.key_attributes.KEY_HELD_DOWN then
    device:emit_component_event(comp, capabilities.button.button.held({ state_change = true }))
  end
end

-- Forza associazione Multi-Channel e reinvia tutti i parametri SW1..SW4
local function configure_associations_and_params(driver, device)
  local hub_node_id = driver.environment_info.hub_zwave_id
  if hub_node_id then
    -- Rimuove associazione singolo canale su Lifeline e imposta Multi-Channel (Node Hub, Ep 0)
    device:send(Association:Remove({ grouping_identifier = 1, node_ids = { hub_node_id } }))
    device:send(MultiChannelAssociation:Set({
      grouping_identifier = 1,
      multi_channel_nodes = { { node_id = hub_node_id, bit_address = false, end_point = 0 } }
    }))
    log.info("Impostata Multi-Channel Association su Lifeline per Hub ID " .. tostring(hub_node_id))
  end

  -- Reinvia i parametri SW1..SW4 attualmente impostati nelle preferenze
  for _, id in ipairs({ "sw1Type", "sw2Type", "sw3Type", "sw4Type" }) do
    local param = PREFERENCE_MAP[id]
    local num_value = tonumber(device.preferences[id]) or 1
    device:send(Configuration:Set({
      parameter_number = param.parameter_number,
      size = param.size,
      configuration_value = num_value
    }))
    log.info(string.format("Forzato Par %d = %d", param.parameter_number, num_value))
  end
end

-- Refresh manuale: riconfigura associazione/parametri e legge tutti e 4 gli ingressi
local function do_refresh(driver, device)
  configure_associations_and_params(driver, device)
  for _, comp_id in ipairs({ "main", "input2", "input3", "input4" }) do
    device:send_to_component(SwitchBinary:Get({}), comp_id)
  end
end

-- Inizializzazione dispositivo
local function device_init(driver, device)
  device:set_component_to_endpoint_fn(component_to_endpoint)
  device:set_endpoint_to_component_fn(endpoint_to_component)

  for _, comp_id in ipairs({ "main", "input2", "input3", "input4" }) do
    local comp = device.profile.components[comp_id]
    if comp then
      device:emit_component_event(comp, capabilities.button.supportedButtonValues(
        { "pushed", "double", "held" }, { visibility = { displayed = false } }
      ))
      device:emit_component_event(comp, capabilities.button.numberOfButtons(
        { value = 1 }, { visibility = { displayed = false } }
      ))
    end
  end
end

-- Invio parametri Z-Wave quando cambi le Impostazioni
local function info_changed(driver, device, event, args)
  if not args.old_st_store or not args.old_st_store.preferences then
    return
  end

  local need_refresh = false

  for id, value in pairs(device.preferences) do
    local old_value = args.old_st_store.preferences[id]
    if old_value ~= value then
      if PREFERENCE_MAP[id] then
        local param = PREFERENCE_MAP[id]
        local num_value = tonumber(value)
        device:send(Configuration:Set({
          parameter_number = param.parameter_number,
          size = param.size,
          configuration_value = num_value
        }))
        log.info(string.format("Inviato Par %d = %d", param.parameter_number, num_value))
      elseif id:sub(1, 8) == "invertSw" then
        need_refresh = true
      end
    end
  end

  if need_refresh then
    for _, comp_id in ipairs({ "main", "input2", "input3", "input4" }) do
      device:send_to_component(SwitchBinary:Get({}), comp_id)
    end
  end
end

local driver_template = {
  supported_capabilities = {
    capabilities.contactSensor,
    capabilities.button,
    capabilities.refresh,
  },
  lifecycle_handlers = {
    init = device_init,
    doConfigure = do_refresh,
    infoChanged = info_changed,
  },
  capability_handlers = {
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = do_refresh,
    },
  },
  zwave_handlers = {
    [cc.SWITCH_BINARY] = {
      [SwitchBinary.REPORT] = switch_binary_report_handler,
    },
    [cc.BASIC] = {
      [Basic.REPORT] = basic_report_handler,
    },
    [cc.CENTRAL_SCENE] = {
      [CentralScene.NOTIFICATION] = central_scene_handler,
    },
  },
}

local shelly_i4_driver = ZwaveDriver("shelly-wave-i4-dc-as-sensors", driver_template)
shelly_i4_driver:run()