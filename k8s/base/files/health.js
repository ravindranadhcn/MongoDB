// Run by the health CronJob. A failed Job means the replica set needs attention.
db.getSiblingDB("admin").auth("monitor", process.env.MONITOR_PASSWORD);
const s = rs.status();
const primary = s.members.find(m => m.stateStr === "PRIMARY");
const problems = [];
if (!primary) problems.push("no primary");
if (s.members.length !== 3) problems.push("expected 3 members, found " + s.members.length);
for (const m of s.members) {
  const lag = primary ? Math.max(0, (primary.optimeDate - m.optimeDate) / 1000) : 0;
  print(m.name + " " + m.stateStr + " lag=" + lag + "s");
  if (!(m.health === 1 && ["PRIMARY", "SECONDARY"].includes(m.stateStr))) problems.push(m.name + " is " + m.stateStr);
  else if (lag >= 60) problems.push(m.name + " lags " + lag + "s");
}
if (problems.length) { print("PROBLEM: " + problems.join("; ")); quit(1); }
print("OK");
