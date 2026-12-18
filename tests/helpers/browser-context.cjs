'use strict';

// Model the separate Agent and permission presets. Capture the tool inventory
// as the standard Agent sees it, not the unscoped registration inventory.
module.exports = function browserContext(id, current = () => 'auto') {
  const agent = { id, session: { id }, ctx: {} };
  const defs = [];
  const ctx = {
    agents: { get: key => key === id ? agent : undefined },
    agentPresets: { composedPreset: scope => scope === agent.ctx ? 'standard' : undefined },
    get: name => name === 'permissionPresets' ? { current } : undefined,
    tools: { include(registry) {
      defs.push(...registry.getAll(agent));
      return () => { defs.length = 0; };
    } },
  };
  return { ctx, agent, defs };
};
