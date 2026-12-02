import { createElement as h, Fragment, useLayoutEffect, useRef, useState } from 'react';
import { createPortal, flushSync } from 'react-dom';
import { createRoot } from 'react-dom/client';
import {
  Button, Dialog, Glass, Modal, SegmentedControl, Select, Sheet, Sidebar,
  SidebarContent, SidebarFooter, SidebarHeader, SidebarProvider, Switch, Toolbar,
} from 'glisse';

const byId = id => document.getElementById(id);

function Slot({ nodes, className, onAttach }) {
  const slot = useRef(null);
  useLayoutEffect(() => {
    const container = slot.current;
    const positions = nodes.map(node => {
      const anchor = document.createComment('');
      node.before(anchor);
      container.append(node);
      return [node, anchor];
    });
    const detach = onAttach?.(container);
    return () => {
      detach?.();
      for (const [node, anchor] of positions) anchor.replaceWith(node);
    };
  }, [nodes, onAttach]);
  return h('div', { ref: slot, className });
}

function Overlay({ host, component, label, close, props }) {
  const [open, setOpen] = useState(host.hidden ? null : true);
  const nodes = useRef([host]);
  useLayoutEffect(() => {
    // The native controllers own the open state. Observe only their individual
    // visibility attributes, never the transcript, generated children or styles.
    const sync = () => setOpen(wasOpen => host.hidden ? (wasOpen === null ? null : false) : true);
    const observer = new MutationObserver(sync);
    observer.observe(host, { attributes: true, attributeFilter: ['hidden'] });
    sync();
    return () => observer.disconnect();
  }, [host]);

  const attachContent = useRef(() => {
    const attributes = ['role', 'aria-modal'].map(name => [name, host.getAttribute(name)]);
    for (const [name] of attributes) host.removeAttribute(name);
    return () => {
      for (const [name, value] of attributes) if (value !== null) host.setAttribute(name, value);
    };
  });
  if (open === null) return null;
  return h(component, {
    ...props,
    open,
    'aria-label': label,
    className: 'codex-overlay',
    onOpenChange: next => { if (!next) close(); },
  }, h(Slot, { nodes: nodes.current, className: 'codex-overlay-content', onAttach: attachContent.current }));
}

function WorkspaceTabs() {
  const [tab, setTab] = useState('files');
  const files = byId('workspace-tab-files');
  const changes = byId('workspace-tab-changes');
  useLayoutEffect(() => {
    const read = () => setTab(changes.classList.contains('active') ? 'changes' : 'files');
    const observer = new MutationObserver(read);
    observer.observe(changes, { attributes: true, attributeFilter: ['class'] });
    read();
    return () => observer.disconnect();
  }, [changes]);
  return h(SegmentedControl, {
    'aria-label': '工作区内容',
    items: [{ value: 'files', label: '文件' }, { value: 'changes', label: '改动' }],
    value: tab,
    onValueChange: value => (value === 'files' ? files : changes).click(),
  });
}

function svgNode(node, key) {
  if (node.nodeType === Node.TEXT_NODE) return node.textContent;
  const props = { key };
  const reactNames = { class: 'className', 'stroke-width': 'strokeWidth', 'stroke-linecap': 'strokeLinecap', 'stroke-linejoin': 'strokeLinejoin' };
  for (const { name, value } of node.attributes) props[reactNames[name] || name] = value;
  return h(node.localName, props, [...node.childNodes].map(svgNode));
}

function buttonPortal(id, primary = false) {
  const original = byId(id);
  const mount = document.createElement('span');
  mount.className = 'codex-button-slot';
  original.replaceWith(mount);
  const icon = h('span', { className: 'codex-control-icon', 'aria-hidden': true }, [...original.children].map(svgNode));
  return createPortal(h(Button, {
    id, icon, size: 'lg', variant: primary ? 'filled' : 'glass',
    className: original.className, title: original.title,
    'aria-label': original.getAttribute('aria-label'),
    'data-mode': original.dataset.mode,
    hidden: original.hidden, disabled: original.disabled,
  }), mount, id);
}

export function initializeGlass() {
  if (!window.HTMLDialogElement?.prototype.showModal) return null;

  const rootEl = document.createElement('div');
  rootEl.className = 'codex-ui-root';
  document.body.append(rootEl);
  const root = createRoot(rootEl);

  const backdrop = document.createElement('img');
  backdrop.className = 'codex-glass-backdrop';
  backdrop.src = '/icons/liquid-glass-backdrop.svg';
  backdrop.alt = '';
  backdrop.setAttribute('aria-hidden', 'true');
  backdrop.draggable = false;
  document.body.prepend(backdrop);
  // Chromium can sample the scrolling page directly. WebKit needs a marked
  // raster source. Only this local image is sampled, never the conversation.
  if (!window.chrome) backdrop.setAttribute('data-glisse-backdrop', '');

  const header = byId('header');
  const composer = byId('msg-input-container');
  const drawer = byId('drawer');
  const toolbar = document.createElement('div');
  header.append(toolbar);
  const drawerSurface = document.createElement('div');
  drawer.append(drawerSurface);
  const layer = document.createElement('div');
  layer.className = 'codex-glass-mount';
  layer.setAttribute('aria-hidden', 'true');
  composer.prepend(layer);

  const navigation = createPortal(h(Toolbar, {
    'aria-label': '会话导航',
    items: ['.header-left', '.header-center', '.header-right'].map(selector =>
      h(Slot, { key: selector, nodes: [header.querySelector(selector)], className: 'codex-toolbar-placement' })),
  }), toolbar, 'toolbar');
  const drawerParts = createPortal(h(SidebarProvider, { open: true, shortcut: false, breakpoint: 0 },
    h(Sidebar, { collapsible: 'none', 'aria-label': '工作区与会话' },
      h(SidebarHeader, null, h(Slot, { nodes: [byId('drawer-header'), byId('drawer-archived-bar')] })),
      h(SidebarContent, null, h(Slot, { nodes: [byId('drawer-body')] })),
      h(SidebarFooter, null, h(Slot, { nodes: [byId('btn-general-settings')] })),
    )), drawerSurface, 'sidebar');

  const overlay = (id, component, label, close, props) => h(Overlay, { key: id, host: byId(id), component, label, close, props });
  const closeWith = id => () => byId(id).click();
  const tabs = document.createElement('div');
  tabs.id = 'workspace-segments';
  byId('workspace-tab-files').before(tabs);
  const staticParts = [
    navigation, drawerParts,
    createPortal(h(Glass, { variant: 'regular', className: 'codex-glass-material' }), layer, 'composer'),
    ...['menu-btn', 'header-new', 'header-more', 'attach-btn', 'followup-btn', 'send-btn'].map(id => buttonPortal(id, id === 'send-btn' || id === 'followup-btn')),
    overlay('session-settings', Sheet, '会话设置', closeWith('session-settings-close')),
    overlay('settings-sheet', Sheet, '设置与状态', closeWith('settings-sheet-close')),
    overlay('native-panel', Modal, '账号与主机', closeWith('native-panel')),
    overlay('workspace-modal', Modal, '工作区', closeWith('workspace-close')),
    overlay('thread-menu', Sheet, '会话操作', closeWith('thread-menu-cancel')),
    overlay('confirm-modal', Dialog, undefined, closeWith('confirm-modal'), { 'aria-labelledby': 'confirm-title', 'aria-describedby': 'confirm-body' }),
    createPortal(h(WorkspaceTabs), tabs, 'workspace-tabs'),
  ];

  const choices = new Map();
  const render = () => root.render(h(Fragment, null, ...staticParts, ...choices.values()));
  flushSync(render);
  document.documentElement.classList.add('codex-liquid-glass');
  const setControl = (host, element) => {
    choices.set(host.id, createPortal(element, host, host.id));
    render();
  };
  return {
    toggles(host, items, disabled, onValueChange) {
      setControl(host, items.map(({ id, title, desc, checked }) => h('div', { key: id, className: 'codex-switch-row' },
        h('span', null, title, desc && h('small', null, desc)),
        h(Switch, {
          'aria-label': title, 'data-granular': id, checked, disabled,
          className: checked ? 'selected' : undefined,
          onCheckedChange: value => onValueChange(id, value),
        }),
      )));
    },
    picker(host, { items, value, label, onValueChange, segmented }) {
      const Control = segmented && items.length >= 2 && items.length <= 5 ? SegmentedControl : Select;
      setControl(host, h(Control, {
        items, value, onValueChange, 'aria-label': label, size: 'lg',
        style: Control === SegmentedControl ? { '--lg-tab-width': `min(84px, (100vw - 96px) / ${items.length})` } : undefined,
        disabled: items.length === 0 || undefined,
      }));
    },
  };
}
