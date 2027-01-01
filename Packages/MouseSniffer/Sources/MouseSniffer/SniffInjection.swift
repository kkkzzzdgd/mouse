/// The JavaScript injected at document start to surface media requests to native code.
///
/// It patches three ways a page fetches video: `fetch`, `XMLHttpRequest`, and HTML media
/// elements (`src` property, `setAttribute`, `load()`). Each hook reports once per URL and
/// content-type pair so m3u8 playlists and media segments do not flood the message channel.
/// The page's own functions keep working with original semantics (return values, `this`, `Arguments`).
enum SniffInjection {
    static let scriptMessageName = "mouseSniff"

    static let source = """
        (function () {
          if (window.__mouseSniffInstalled) { return; }
          window.__mouseSniffInstalled = true;
          var sent = Object.create(null);
          var messageName = '\(scriptMessageName)';

          function report(info) {
            try {
              var url = String(info.url || '');
              if (!url || url.indexOf('blob:') === 0 || url.indexOf('data:') === 0) { return; }
              try { url = new URL(url, document.baseURI || window.location.href).href; } catch (e) {}
              var key = info.kind + '|' + url;
              if (sent[key]) { return; }
              sent[key] = 1;
              if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers[messageName]) { return; }
              window.webkit.messageHandlers[messageName].postMessage({
                url: url,
                kind: info.kind || '',
                contentType: info.contentType || '',
                referer: document.referrer || window.location.href,
                ua: navigator.userAgent,
                cookie: document.cookie || '',
                headers: info.headers || {},
                page: window.location.href
              });
            } catch (e) {}
          }

          if (window.fetch) {
            var originalFetch = window.fetch;
            window.fetch = function (input, init) {
              try {
                var url = typeof input === 'string' ? input : (input && input.url ? input.url : '');
                var method = (init && init.method) || (input && input.method) || 'GET';
                var headers = {};
                if (init && init.headers) {
                  if (typeof init.headers.forEach === 'function') {
                    init.headers.forEach(function (v, k) { headers[k] = v; });
                  } else {
                    for (var key in init.headers) { headers[key] = String(init.headers[key]); }
                  }
                }
                if (/m3u8|\\.mpd|\\.mp4|video/i.test(String(url)) || method.toUpperCase() !== 'GET') {
                  report({ url: url, kind: 'fetch', headers: headers });
                }
              } catch (e) {}
              return originalFetch.apply(this, arguments).then(function (response) {
                try {
                  var ct = response && response.headers ? (response.headers.get('content-type') || '') : '';
                  var finalURL = response && response.url ? response.url : '';
                  if (/mpegurl|dash\\+xml|video/i.test(ct) || /\\.m3u8|\\.mpd/i.test(String(finalURL))) {
                    report({ url: finalURL, kind: 'fetch-res', contentType: ct });
                  }
                } catch (e) {}
                return response;
              });
            };
          }

          if (window.XMLHttpRequest) {
            var originalOpen = XMLHttpRequest.prototype.open;
            var originalSend = XMLHttpRequest.prototype.send;
            var originalSetHeader = XMLHttpRequest.prototype.setRequestHeader;
            XMLHttpRequest.prototype.open = function (method, url) {
              this.__mouseUrl = url;
              this.__mouseHeaders = {};
              return originalOpen.apply(this, arguments);
            };
            XMLHttpRequest.prototype.setRequestHeader = function (name, value) {
              try { if (this.__mouseHeaders) { this.__mouseHeaders[name] = value; } } catch (e) {}
              return originalSetHeader.apply(this, arguments);
            };
            XMLHttpRequest.prototype.send = function () {
              var self = this;
              try {
                if (self.__mouseUrl && (/m3u8|\\.mpd|video/i.test(String(self.__mouseUrl)))) {
                  report({ url: String(self.__mouseUrl), kind: 'xhr', headers: self.__mouseHeaders || {} });
                }
                self.addEventListener('readystatechange', function () {
                  if (self.readyState !== 4) { return; }
                  var ct = '';
                  try { ct = self.getResponseHeader('content-type') || ''; } catch (e) {}
                  if (/mpegurl|dash\\+xml|video/i.test(ct)) {
                    report({ url: self.responseURL || self.__mouseUrl, kind: 'xhr-res', contentType: ct });
                  }
                });
              } catch (e) {}
              return originalSend.apply(this, arguments);
            };
          }

          function watchMedia(element) {
            var seenSrc = '';
            function check() {
              try {
                var current = element.currentSrc || element.src || element.getAttribute('src');
                if (current && current !== seenSrc) {
                  seenSrc = current;
                  report({ url: current, kind: 'media' });
                }
                var sources = element.querySelectorAll ? element.querySelectorAll('source[src]') : [];
                for (var i = 0; i < sources.length; i++) {
                  report({ url: sources[i].src, kind: 'source' });
                }
              } catch (e) {}
            }
            try {
              element.addEventListener('loadstart', check, true);
              element.addEventListener('play', check, true);
              element.addEventListener('loadedmetadata', check, true);
            } catch (e) {}
            var descriptor = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
            if (descriptor && descriptor.set) {
              Object.defineProperty(element, 'src', {
                configurable: true,
                get: function () { return descriptor.get.call(this); },
                set: function (value) { descriptor.set.call(this, value); check(); }
              });
            }
          }

          if (window.MutationObserver) {
            var observer = new MutationObserver(function (mutations) {
              for (var i = 0; i < mutations.length; i++) {
                var nodes = mutations[i].addedNodes || [];
                for (var j = 0; j < nodes.length; j++) {
                  var node = nodes[j];
                  if (!node || node.nodeType !== 1) { continue; }
                  if (node.tagName === 'VIDEO' || node.tagName === 'AUDIO') { watchMedia(node); }
                  var found = node.querySelectorAll ? node.querySelectorAll('video, audio') : [];
                  for (var k = 0; k < found.length; k++) { watchMedia(found[k]); }
                }
              }
            });
            if (document.documentElement) {
              observer.observe(document.documentElement, { childList: true, subtree: true });
            }
          }

          var existing = document.querySelectorAll ? document.querySelectorAll('video, audio') : [];
          for (var i = 0; i < existing.length; i++) { watchMedia(existing[i]); }
          if (HTMLMediaElement.prototype.load) {
            var originalLoad = HTMLMediaElement.prototype.load;
            HTMLMediaElement.prototype.load = function () {
              try {
                if (this.src) { report({ url: this.src, kind: 'media-load' }); }
                var sources = this.querySelectorAll ? this.querySelectorAll('source[src]') : [];
                for (var i = 0; i < sources.length; i++) { report({ url: sources[i].src, kind: 'source' }); }
              } catch (e) {}
              return originalLoad.apply(this, arguments);
            };
          }
        })();
        """
}
