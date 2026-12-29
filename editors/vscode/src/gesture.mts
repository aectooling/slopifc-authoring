// One drag of the mouse, from the press of the button until it is let go. Esc,
// another window or another file cancels it. Other keys do nothing meanwhile, so
// that the text stays as the drag knows it.
let cancel: (() => void) | undefined;
export const letGo = () => cancel?.();
export function gesture(
  move: (e: PointerEvent) => void,
  end: (cancelled: boolean) => void,
) {
  letGo();
  const stop = (cancelled: boolean) => {
    cancel = undefined;
    removeEventListener("pointermove", move);
    removeEventListener("pointerup", up);
    removeEventListener("pointercancel", letGo);
    removeEventListener("blur", letGo);
    removeEventListener("keydown", key, true);
    end(cancelled);
  };
  const up = () => stop(false);
  const key = (e: KeyboardEvent) => {
    e.preventDefault();
    e.stopPropagation();
    if (e.key === "Escape") letGo();
  };
  cancel = () => stop(true);
  addEventListener("pointermove", move);
  addEventListener("pointerup", up);
  addEventListener("pointercancel", letGo);
  addEventListener("blur", letGo);
  addEventListener("keydown", key, true);
}
