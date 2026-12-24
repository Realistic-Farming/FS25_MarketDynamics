# Mutation battery for MD-settings_admin_gate_spec_test.lua.
# Run: python3 tools/test/mutate_md_settings_admin.py. Each mutant applies exactly once and must be KILLED;
# the source file is restored at the end.
import subprocess, os
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
F = 'src/events/MDMSettingsSyncEvent.lua'
orig = open(F).read()
GATE = "        local isAuthorized = MDMSettingsSyncEvent.isAdminConnection(connection)\n"
M = [
 ("farm manager accepted again", GATE, GATE + "        do local f = g_farmManager and g_farmManager:getFarmByUserId(userId); if f and f:isUserFarmManager(userId) then isAuthorized = true end end\n"),
 ("everyone accepted", GATE, "        local isAuthorized = true\n"),
 ("nobody accepted", GATE, "        local isAuthorized = false\n"),
 ("host connection not accepted", "        if connection:getIsServer() then\n            isAdmin = true", "        if false then\n            isAdmin = true"),
 ("every connection counts as host", "        if connection:getIsServer() then", "        if true then"),
 ("master test negated", "isAdmin = user ~= nil and user:getIsMasterUser() == true", "isAdmin = user ~= nil and user:getIsMasterUser() ~= true"),
 ("missing user accepted", "isAdmin = user ~= nil and user:getIsMasterUser() == true", "isAdmin = user == nil or user:getIsMasterUser() == true"),
 ("truthy answer accepted", "isAdmin = user ~= nil and user:getIsMasterUser() == true", "isAdmin = user ~= nil and user:getIsMasterUser() ~= false"),
 ("no pcall in the admin test", "    local ok, err = pcall(function()\n        if connection:getIsServer() then", "    local ok, err = true, (function()\n        if connection:getIsServer() then"),
 ("admin check failure not logged", "        MDMLog.warn(\"MDMSettingsSyncEvent: admin check failed: \" .. tostring(err))", "        local _ = err"),
 ("nil connection accepted", "    if connection == nil then return false end\n    local isAdmin = false", "    if connection == nil then return true end\n    local isAdmin = false"),
 ("refused sender not answered", "            MDMSettingsSyncEvent.sendToClient(connection)", "            local _ = nil"),
 ("refused sender still applied", "        else\n            MDMLog.warn(\"MDMSettingsSyncEvent: unauthorized", "        else\n            MDMSettingsSyncEvent.applyServerWide(g_MarketDynamics.settings, self.settings)\n            MDMLog.warn(\"MDMSettingsSyncEvent: unauthorized"),
 ("refused sender still broadcast", "        else\n            MDMLog.warn(\"MDMSettingsSyncEvent: unauthorized", "        else\n            g_server:broadcastEvent(self, false, connection)\n            MDMLog.warn(\"MDMSettingsSyncEvent: unauthorized"),
 ("volatility applied before the gate", "        if isAuthorized then\n", "        if g_MarketDynamics.marketEngine then g_MarketDynamics.marketEngine.volatilityScale = self.volatilityScale end\n        if isAuthorized then\n"),
 ("user lookup not contained", "    pcall(function() userId = g_currentMission.userManager:getUserIdByConnection(connection) end)", "    userId = g_currentMission.userManager:getUserIdByConnection(connection)"),
]
killed = 0
try:
    for name, a, b in M:
        assert orig.count(a) == 1, (name, orig.count(a))
        open(F, 'w').write(orig.replace(a, b))
        r = subprocess.run(['node', 'tools/test/run-tests.mjs'], capture_output=True, text=True)
        k = r.returncode != 0
        killed += k
        print(('KILLED  ' if k else 'SURVIVED'), name)
finally:
    open(F, 'w').write(orig)
print(f"killed {killed}/{len(M)}")
