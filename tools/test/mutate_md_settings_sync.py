# Mutation battery for MD-settings_sync_table_spec_test.lua.
# Run: python3 tools/test/mutate_md_settings_sync.py. Each mutant applies exactly once and must be KILLED;
# the source file is restored at the end.
import subprocess,sys,os
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
F='src/events/MDMSettingsSyncEvent.lua'
orig=open(F).read()
M=[
("client assignment restored","""        MDMSettingsSyncEvent.applyServerWide(g_MarketDynamics.settings, self.settings)
        if g_MarketDynamics.marketEngine then
            g_MarketDynamics.marketEngine.volatilityScale = self.volatilityScale
        end
        MDMLog.info("MDMSettingsSyncEvent: client""","""        g_MarketDynamics.settings = self.settings
        if g_MarketDynamics.marketEngine then
            g_MarketDynamics.marketEngine.volatilityScale = self.volatilityScale
        end
        MDMLog.info("MDMSettingsSyncEvent: client"""),
("server assignment restored","""            MDMSettingsSyncEvent.applyServerWide(g_MarketDynamics.settings, self.settings)
            if""","""            g_MarketDynamics.settings = self.settings
            if"""),
("drop pricesEnabled",'"pricesEnabled", "useRealDays"','"useRealDays"'),
("drop disabledEvents",'"disabledEvents", "eventCustomFillTypes",\n}','"eventCustomFillTypes",\n}'),
("drop eventCustomFillTypes",'"disabledEvents", "eventCustomFillTypes",\n}','"disabledEvents",\n}'),
("drop eventFrequency",'"eventsEnabled", "eventFrequency",','"eventsEnabled",'),
("drop futuresPenalty",'"futuresPenalty", "eventsEnabled"','"eventsEnabled"'),
("personal key in server list",'"experimentalSystems", "disabledEvents"','"experimentalSystems", "showContractHUD", "disabledEvents"'),
("debugMode in server list",'"pricesEnabled", "useRealDays"','"pricesEnabled", "debugMode", "useRealDays"'),
("applyServerWide no-op","    for _, key in ipairs(MDMSettingsSyncEvent.SERVER_WIDE_KEYS) do\n        local value","    for _, key in ipairs({}) do\n        local value"),
("copy only into an empty slot","        if value ~= nil then target[key] = value end","        if value ~= nil and target[key] == nil then target[key] = value end"),
("nil wipes the live value","        if value ~= nil then target[key] = value end","        target[key] = value"),
("table values shared, not copied","            value = copy\n","            value = value\n"),
("fill-type lists shared","                    v = inner\n","                    v = v\n"),
("nil target guard removed",'if type(target) ~= "table" or type(received) ~= "table" then return end','if type(received) ~= "table" then return end'),
("logger follows remote debugMode","        -- debugMode is personal: the logger keeps this player's own choice.\n","        MDMLog.debugEnabled = self.settings.debugMode\n"),
("server broadcast removed","g_server:broadcastEvent(self, false, connection)","local _ = nil"),
("client volatilityScale dropped","""        MDMSettingsSyncEvent.applyServerWide(g_MarketDynamics.settings, self.settings)
        if g_MarketDynamics.marketEngine then
            g_MarketDynamics.marketEngine.volatilityScale = self.volatilityScale
        end
        MDMLog.info("MDMSettingsSyncEvent: client""","""        MDMSettingsSyncEvent.applyServerWide(g_MarketDynamics.settings, self.settings)
        MDMLog.info("MDMSettingsSyncEvent: client"""),
]
killed=0
for name,a,b in M:
    assert orig.count(a)==1,(name,orig.count(a))
    open(F,'w').write(orig.replace(a,b))
    r=subprocess.run(['node','tools/test/run-tests.mjs'],capture_output=True,text=True)
    k=r.returncode!=0
    killed+=k
    print(('KILLED  ' if k else 'SURVIVED'),name)
open(F,'w').write(orig)
print(f"killed {killed}/{len(M)}")
