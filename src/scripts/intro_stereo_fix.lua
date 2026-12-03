-- Intro cutscene in both eyes. Headset-verified by Bob 2026-12-02 (first shipped in diag_intro_pickup.lua, beta.3).
--
-- The New Game intro (LS_StartGame_SecondPass4) cuts to a spawnable CineCameraActor whose camera
-- carries a screen-space post-process (PPI_Screen_Droplets, animated vignette and fringe). Under
-- UEVR native stereo that post-process leaves the right eye's world black. While a CineCameraActor
-- is the view target we zero its PostProcessBlendWeight; the pawn camera is never touched.
-- Keep VR_NativeStereoFix=false: turning it on broke the right eye in gameplay and froze the hands.
-- UE 5.6 checked: CameraComponent.h:317 PostProcessBlendWeight (Interp, BlueprintReadWrite);
-- CineCameraActor.h:86 GetCineCameraComponent; Controller.h:250 GetViewTarget.

local fix = {}

function fix.is_cine_chain(chain)
    for _, n in ipairs(chain or {}) do
        if n == "CineCameraActor" then return true end
    end
    return false
end

-- Zero the cine camera's post-process weight. Returns true only when it wrote a new value.
function fix.apply(view_target, chain)
    if view_target == nil or not fix.is_cine_chain(chain) then return false end
    local ok_c, cam = pcall(function() return view_target:GetCineCameraComponent() end)
    if not ok_c or cam == nil then return false end
    local ok_w, w = pcall(function() return cam.PostProcessBlendWeight end)
    if not ok_w or w == 0 then return false end
    return (pcall(function() cam.PostProcessBlendWeight = 0.0 end))
end

if uevr == nil or uevr.params == nil or uevr.sdk == nil then return fix end -- desk tests

local api = uevr.api

local function class_chain(o)
    local out = {}
    local ok, cls = pcall(function() return o:get_class() end)
    while ok and cls ~= nil and #out < 32 do
        local okn, n = pcall(function() return cls:get_fname():to_string() end)
        out[#out + 1] = okn and n or "?"
        local oks, s = pcall(function() return cls:get_super_struct() end)
        if not oks then break end
        cls = s
    end
    return out
end

local function full_name(o)
    if o == nil then return "nil" end
    local ok, n = pcall(function() return o:get_full_name() end)
    return ok and tostring(n) or "?"
end

-- The class chain is only rebuilt when the view target changes (compared by full name, since a
-- wrapper object may differ per call). Sequencer can re-animate the weight, so apply every tick
-- but log once per view target.
local last_name, last_chain, logged = nil, {}, false
uevr.sdk.callbacks.on_pre_engine_tick(function()
    pcall(function()
        local pc = api:get_player_controller(0)
        if pc == nil then return end
        local vt = pc:GetViewTarget()
        local name = full_name(vt)
        if name ~= last_name then
            last_name, logged = name, false
            last_chain = vt and class_chain(vt) or {}
        end
        if fix.apply(vt, last_chain) and not logged then
            logged = true
            print("[intro_stereo_fix] zeroed post-process on " .. name)
        end
    end)
end)

return fix
