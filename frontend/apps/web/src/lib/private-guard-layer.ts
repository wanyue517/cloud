interface Layer {
  element: HTMLElement
  root: ShadowRoot
  intact: () => boolean
  dispose: () => void
}

/** Best-effort DOM tamper resistance. Sensitive data and permissions must be invalidated separately. */
export function installPrivateGuardLayer(create: () => Layer, app: HTMLElement) {
  let disposed = false
  let queued = false
  let layer: Layer | undefined
  const previousFilter = app.style.getPropertyValue('filter')
  const previousPriority = app.style.getPropertyPriority('filter')
  const previousInert = app.inert
  const previousAria = app.getAttribute('aria-hidden')
  const canonical = document.createElement('div')
  canonical.style.cssText = 'position:fixed!important;inset:0!important;width:100vw!important;height:100dvh!important;display:flex!important;align-items:center!important;justify-content:center!important;z-index:2147483647!important;visibility:visible!important;opacity:1!important;pointer-events:auto!important;transform:none!important;filter:none!important;clip-path:none!important;overflow:auto!important;overscroll-behavior:contain!important;background:color-mix(in srgb,var(--background,#f2f2f7) 65%,transparent)!important;backdrop-filter:blur(20px)!important;-webkit-backdrop-filter:blur(20px)!important;isolation:isolate!important;'
  const style = canonical.style.cssText
  const observer = new MutationObserver(() => {
    if (queued || disposed) return
    queued = true
    queueMicrotask(() => { queued = false; ensure() })
  })
  function ensure() {
    if (disposed || !document.body) return
    observer.disconnect()
    if (!layer?.element.isConnected || !layer.intact()) {
      layer?.dispose()
      layer?.element.remove()
      layer = create()
    }
    if (layer.element.parentElement !== document.body || layer.element.nextSibling) document.body.append(layer.element)
    if (layer.element.style.cssText !== style) layer.element.style.cssText = style
    layer.element.removeAttribute('hidden')
    layer.element.removeAttribute('inert')
    layer.element.setAttribute('aria-hidden', 'false')
    app.style.setProperty('filter', 'blur(14px)', 'important')
    app.inert = true
    app.setAttribute('aria-hidden', 'true')
    observer.observe(document.documentElement, { childList: true })
    observer.observe(document.body, { childList: true })
    observer.observe(app, { attributes: true, attributeFilter: ['style', 'inert', 'aria-hidden'] })
    observer.observe(layer.element, { attributes: true, childList: true })
    observer.observe(layer.root, { attributes: true, childList: true, subtree: true })
  }
  ensure()
  return () => {
    disposed = true
    observer.disconnect()
    layer?.dispose()
    layer?.element.remove()
    if (previousFilter) app.style.setProperty('filter', previousFilter, previousPriority)
    else app.style.removeProperty('filter')
    app.inert = previousInert
    if (previousAria === null) app.removeAttribute('aria-hidden')
    else app.setAttribute('aria-hidden', previousAria)
  }
}
