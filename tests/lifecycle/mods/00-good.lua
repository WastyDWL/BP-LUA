events.on("failed_load",function() _G.good_event_count=(_G.good_event_count or 0)+1 end)
console.register("ROLLBACKCMD",function() _G.good_command_count=(_G.good_command_count or 0)+1 end)
