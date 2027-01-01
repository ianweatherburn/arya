// fadeIn.js — <img use:fadeIn>: a placeholder while the image loads, then a
// short fade instead of popping in. The styles (.img-wait, .shimmer, .img-in)
// are in app.css. Only placeholders on screen shimmer: a grid can hold
// hundreds of images that are still waiting to be scrolled to.

const watcher = typeof IntersectionObserver === 'undefined' ? null
  : new IntersectionObserver((entries) => {
      for (const e of entries) e.target.classList.toggle('shimmer', e.isIntersecting);
    });

export function fadeIn(img) {
  if (img.complete && img.naturalWidth > 0) return;
  img.classList.add('img-wait');
  watcher?.observe(img);

  const settle = () => {
    watcher?.unobserve(img);
    img.classList.remove('img-wait', 'shimmer');
  };
  // Once only: a later change of src (another thumbnail size) swaps in place.
  const onLoad = () => { settle(); img.classList.add('img-in'); };
  img.addEventListener('load', onLoad, { once: true });
  img.addEventListener('error', settle, { once: true });

  return {
    destroy() {
      watcher?.unobserve(img);
      img.removeEventListener('load', onLoad);
      img.removeEventListener('error', settle);
    }
  };
}
