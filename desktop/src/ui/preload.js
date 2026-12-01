'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('od', {
  discover: () => ipcRenderer.invoke('od:discover'),
  probe: (addr) => ipcRenderer.invoke('od:probe', addr),
  connect: (v) => ipcRenderer.invoke('od:connect', v),
  disconnect: () => ipcRenderer.invoke('od:disconnect'),
});
