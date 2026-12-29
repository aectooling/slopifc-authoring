export const element = (tag, props = {}, ...children) => {
  const dom = Object.assign(document.createElement(tag), props);
  dom.append(...children);
  return dom;
};
