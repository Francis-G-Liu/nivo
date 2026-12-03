import Foundation

/// The JavaScript the hidden browser runs. Each script returns a JSON string, which `FeedWeb` decodes
/// into typed payloads. Kept apart from the loading code so what is read from a page can be reviewed
/// and tested without a web view.
enum FeedScripts {
    /// Search result links and snippets. Covers Bing's result list and DuckDuckGo's HTML page.
    static let searchJS = #"""
    (() => {
      const clean = value => (value || '').replace(/\s+/g, ' ').trim();
      const absolute = value => { try { return new URL(value, location.href).href; } catch (error) { return null; } };
      let anchors = [...document.querySelectorAll(
        '#b_results li.b_algo h2 a, #b_results .b_algo h2 a, #links .result__a, a.result__a, .results .result__title a'
      )];
      if (anchors.length === 0) {
        // Some Bing result pages skip the heading. Take each result's title link instead, leaving out
        // the site-name link that sits beside it.
        anchors = [...document.querySelectorAll('#b_results li.b_algo a[href], #b_results .b_algo a[href]')]
          .filter(anchor => !anchor.classList.contains('tilk') && clean(anchor.innerText).length >= 8);
      }
      const hits = [];
      const seen = new Set();
      for (const anchor of anchors) {
        const url = absolute(anchor.getAttribute('href') || anchor.href);
        const title = clean(anchor.innerText);
        if (!url || !title || seen.has(url)) continue;
        seen.add(url);
        const box = anchor.closest('li.b_algo') || anchor.closest('.result') || anchor.closest('li');
        let snippet = '';
        if (box) {
          const piece = box.querySelector('.b_caption p, .result__snippet, p');
          snippet = clean(piece ? piece.innerText : box.innerText);
        }
        hits.push({ title: title, url: url, snippet: snippet.slice(0, 300) });
        if (hits.length >= 12) break;
      }
      return JSON.stringify(hits);
    })()
    """#

    /// One article page: its title, site, dates, icon, readable blocks and pictures.
    static let pageJS = #"""
    (() => {
      const clean = value => (value || '').replace(/\s+/g, ' ').trim();
      const absolute = value => { try { return new URL(value, location.href).href; } catch (error) { return null; } };
      const meta = names => {
        for (const name of names) {
          const element = document.querySelector('meta[property="' + name + '"], meta[name="' + name + '"]');
          if (element && element.content) return element.content;
        }
        return '';
      };
      const noisy = 'nav, footer, header, aside, form, .ad, .ads, [class*="advert"], [class*="related"], [class*="share"], [class*="subscribe"], [class*="cookie"], [class*="newsletter"]';
      const candidates = [
        document.querySelector('article'),
        document.querySelector('main'),
        document.querySelector('[role="main"]'),
        document.querySelector('.article-body, .post-content, .entry-content'),
        document.body
      ];
      let root = document.body;
      let best = 0;
      for (const candidate of candidates) {
        if (!candidate) continue;
        let length = 0;
        for (const paragraph of candidate.querySelectorAll('p')) length += (paragraph.innerText || '').length;
        if (length > best) { best = length; root = candidate; }
      }
      const blocks = [];
      const seenText = new Set();
      for (const element of root.querySelectorAll('h2, h3, p, blockquote, li')) {
        if (element.closest(noisy)) continue;
        let text = clean(element.innerText);
        if (!text || text.length < 40 || text.length > 1600) continue;
        if (seenText.has(text)) continue;
        seenText.add(text);
        const tag = element.tagName.toLowerCase();
        const type = tag === 'blockquote' ? 'quote' : (tag === 'h2' || tag === 'h3') ? 'heading' : 'paragraph';
        blocks.push({ type: type, text: text });
        if (blocks.length >= 120) break;
      }
      const images = [];
      const seenImages = new Set();
      const addImage = (raw, alt, width, height) => {
        const url = absolute(raw);
        if (!url || seenImages.has(url)) return;
        if (!/^https:/i.test(url)) return;
        if (/\.svg($|\?)/i.test(url)) return;
        if (width && height && (width < 200 || height < 120)) return;
        seenImages.add(url);
        images.push({ url: url, alt: clean(alt), width: width || 0, height: height || 0 });
      };
      const ogImage = meta(['og:image', 'og:image:url', 'twitter:image']);
      if (ogImage) addImage(ogImage, meta(['og:image:alt', 'twitter:image:alt']), 0, 0);
      for (const image of root.querySelectorAll('img')) {
        addImage(image.currentSrc || image.src || image.getAttribute('data-src') || '',
                 image.alt, image.naturalWidth, image.naturalHeight);
        if (images.length >= 8) break;
      }
      const icon = document.querySelector('link[rel~="icon"], link[rel="apple-touch-icon"]');
      const canonical = document.querySelector('link[rel="canonical"]');
      const time = document.querySelector('time[datetime]');
      const h1 = document.querySelector('h1');
      const title = clean(meta(['og:title', 'twitter:title']) || (h1 ? h1.innerText : '') || document.title);
      return JSON.stringify({
        url: location.href,
        canonical: absolute(canonical ? canonical.href : ''),
        title: title,
        siteName: clean(meta(['og:site_name', 'application-name'])),
        icon: absolute(icon ? icon.href : ''),
        published: clean(meta(['article:published_time', 'og:article:published_time', 'datePublished'])) ||
                   (time ? clean(time.getAttribute('datetime')) : ''),
        updated: clean(meta(['article:modified_time', 'dateModified'])),
        text: blocks.map(block => block.text).join('\n\n'),
        blocks: blocks,
        images: images
      });
    })()
    """#

    /// The page's title and opening text, so a consent or human-check wall can be recognized before it
    /// is read as an article.
    static let humanCheckJS = #"""
    (() => {
      const clean = value => (value || '').replace(/\s+/g, ' ').trim();
      return JSON.stringify({
        title: clean(document.title),
        text: clean(document.body ? document.body.innerText : '').slice(0, 600)
      });
    })()
    """#
}
