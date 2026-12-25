events.on("failed_load",function() _G.bad_event_count=(_G.bad_event_count or 0)+1 end)
console.register("ROLLBACKCMD",function() _G.bad_command_count=(_G.bad_command_count or 0)+1 end)
console.register("FAILEDONLY",function() end)
error("fixture: deliberate load error")
