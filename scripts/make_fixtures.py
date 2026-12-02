# Generates the XCF test fixtures (and reference PNGs) for XCFKit.
# Run through scripts/make-fixtures.sh, which executes this inside GIMP 3
# (gimp-console --batch-interpreter=python-fu-eval). All drawing is
# deterministic: rectangle selections, solid fills and linear gradients only.
import os
import traceback

import gi
gi.require_version('Gimp', '3.0')
from gi.repository import Gimp, Gegl, Gio, GLib  # noqa: E402

OUT = os.environ.get('XCF_FIXTURE_DIR', '.')
W, H = 150, 100
LOG = []


def log(msg):
    LOG.append(msg)
    print('FIXTURE: ' + msg, flush=True)


def color(r, g, b, a=255):
    c = Gegl.Color.new('black')
    c.set_rgba(r / 255.0, g / 255.0, b / 255.0, a / 255.0)
    return c


def set_fg(c):
    Gimp.context_set_foreground(c)


def set_bg(c):
    Gimp.context_set_background(c)


def gradient(drawable, c1, c2, x1, y1, x2, y2):
    set_fg(c1)
    set_bg(c2)
    Gimp.context_set_gradient_fg_bg_rgb()
    drawable.edit_gradient_fill(Gimp.GradientType.LINEAR, 0.0, False, 1, 0.2,
                                False, x1, y1, x2, y2)


def rect(image, drawable, x, y, w, h, c):
    """Solid-fill a rectangle given in image coordinates."""
    image.select_rectangle(Gimp.ChannelOps.REPLACE, x, y, w, h)
    set_fg(c)
    drawable.edit_fill(Gimp.FillType.FOREGROUND)
    Gimp.Selection.none(image)


def hole(image, drawable, x, y, w, h):
    image.select_rectangle(Gimp.ChannelOps.REPLACE, x, y, w, h)
    drawable.edit_clear()
    Gimp.Selection.none(image)


def new_image(w=W, h=H):
    return Gimp.Image.new(w, h, Gimp.ImageBaseType.RGB)


def add_layer(image, name, w, h, rgba=True, opacity=100.0,
              mode=Gimp.LayerMode.NORMAL, parent=None, pos=0):
    t = Gimp.ImageType.RGBA_IMAGE if rgba else Gimp.ImageType.RGB_IMAGE
    layer = Gimp.Layer.new(image, name, w, h, t, opacity, mode)
    image.insert_layer(layer, parent, pos)
    if rgba:
        layer.fill(Gimp.FillType.TRANSPARENT)
    return layer


def background(image, parent=None, pos=0):
    bg = add_layer(image, 'background', W, H, rgba=False, parent=parent, pos=pos)
    gradient(bg, color(30, 70, 190), color(240, 200, 40), 0, 0, W, H)
    return bg


def two_layers():
    """The shared 'rgb8-two-layers' content. Returns (image, top_layer)."""
    image = new_image()
    background(image)
    top = add_layer(image, 'top', 80, 60, opacity=60.0)
    # Draw with the layer at (0, 0) so image coords == layer coords, then move.
    top.set_offsets(0, 0)
    rect(image, top, 0, 0, 40, 60, color(220, 30, 30))
    rect(image, top, 40, 0, 40, 60, color(30, 40, 220))
    hole(image, top, 25, 15, 30, 30)
    top.set_offsets(-20, 50)
    return image, top


def bars(image, layer):
    """Three vertical colour bars with transparent margins above and below."""
    layer.set_offsets(0, 0)
    rect(image, layer, 0, 20, 50, 60, color(230, 150, 50))
    rect(image, layer, 50, 20, 50, 60, color(120, 200, 130))
    rect(image, layer, 100, 20, 50, 60, color(110, 90, 220))


def mode_image(mode, opacity=100.0):
    image = new_image()
    background(image)
    top = add_layer(image, 'bars', W, H, opacity=opacity, mode=mode)
    bars(image, top)
    return image


def add_gradient_mask(image, layer):
    mask = layer.create_mask(Gimp.AddMaskType.WHITE)
    layer.add_mask(mask)
    gradient(mask, color(0, 0, 0), color(255, 255, 255), 0, 0, W, 0)
    return mask


def save_xcf(image, name):
    path = os.path.join(OUT, name + '.xcf')
    Gimp.file_save(Gimp.RunMode.NONINTERACTIVE, image, Gio.File.new_for_path(path), None)


def export_reference(image, name):
    """Export the visible projection as 8-bit RGBA PNG (straight alpha)."""
    dup = image.duplicate()
    if dup.get_base_type() != Gimp.ImageBaseType.RGB:
        dup.convert_rgb()
    out = Gimp.Image.new_with_precision(image.get_width(), image.get_height(),
                                        Gimp.ImageBaseType.RGB,
                                        Gimp.Precision.U8_NON_LINEAR)
    proj = Gimp.Layer.new_from_visible(dup, out, 'projection')
    out.insert_layer(proj, None, 0)
    if not proj.has_alpha():
        proj.add_alpha()
    path = os.path.join(OUT, name + '.png')
    pdb = Gimp.get_pdb().lookup_procedure('file-png-export')
    cfg = pdb.create_config()
    cfg.set_property('image', out)
    cfg.set_property('file', Gio.File.new_for_path(path))
    cfg.set_property('format', 'rgba8')
    for k in ('interlaced', 'bkgd', 'offs', 'phys', 'time', 'save-transparent',
              'include-exif', 'include-iptc', 'include-xmp',
              'include-color-profile', 'include-thumbnail', 'include-comment'):
        cfg.set_property(k, False)
    cfg.set_property('optimize-palette', False)
    cfg.set_property('compression', 9)
    res = pdb.run(cfg)
    if res.index(0) != Gimp.PDBStatusType.SUCCESS:
        raise RuntimeError('png export failed for ' + name)
    out.delete()
    dup.delete()


def emit(image, name, png=True):
    save_xcf(image, name)
    if png:
        export_reference(image, name)
    log('wrote ' + name)


def convert(image, precision):
    image.convert_precision(precision)
    return image


def main():
    # --- basic RGB 8 ---------------------------------------------------
    image = new_image()
    background(image)
    emit(image, 'rgb8-opaque')

    image, top = two_layers()
    emit(image, 'rgb8-two-layers')

    top.set_visible(False)
    emit(image, 'rgb8-hidden')

    image, top = two_layers()
    top.set_offsets(0, 0)
    add_gradient_mask(image, top)
    top.set_offsets(-20, 50)
    emit(image, 'rgb8-mask')
    top.set_apply_mask(False)
    emit(image, 'rgb8-mask-disabled')

    # --- gray / indexed ------------------------------------------------
    image, _ = two_layers()
    image.convert_grayscale()
    emit(image, 'gray8')

    image, _ = two_layers()
    image.convert_indexed(Gimp.ConvertDitherType.NONE,
                          Gimp.ConvertPaletteType.GENERATE, 16, False, False, '')
    emit(image, 'indexed')

    # --- precisions ----------------------------------------------------
    P = Gimp.Precision
    for name, prec in (('rgb16-linear', P.U16_LINEAR),
                       ('rgb16-gamma', P.U16_NON_LINEAR),
                       ('rgb32int-linear', P.U32_LINEAR),
                       ('half-linear', P.HALF_LINEAR),
                       ('float-linear', P.FLOAT_LINEAR),
                       ('float-gamma', P.FLOAT_NON_LINEAR),
                       ('double-linear', P.DOUBLE_LINEAR)):
        image, _ = two_layers()
        convert(image, prec)
        emit(image, name)

    # --- zlib ----------------------------------------------------------
    # GIMP 3.2's XCF save has no per-file compression choice through the API
    # (compression is fixed by the GIMP build); handled by the README note and
    # the check in make-fixtures.sh, see Fixtures/README.md.

    # --- layer modes ---------------------------------------------------
    L = Gimp.LayerMode
    modes = (('normal', L.NORMAL, L.NORMAL_LEGACY),
             ('multiply', L.MULTIPLY, L.MULTIPLY_LEGACY),
             ('screen', L.SCREEN, L.SCREEN_LEGACY),
             ('overlay', L.OVERLAY, L.OVERLAY_LEGACY),
             ('softlight', L.SOFTLIGHT, L.SOFTLIGHT_LEGACY),
             ('hardlight', L.HARDLIGHT, L.HARDLIGHT_LEGACY),
             ('darken', L.DARKEN_ONLY, L.DARKEN_ONLY_LEGACY),
             ('lighten', L.LIGHTEN_ONLY, L.LIGHTEN_ONLY_LEGACY),
             ('addition', L.ADDITION, L.ADDITION_LEGACY),
             ('subtract', L.SUBTRACT, L.SUBTRACT_LEGACY),
             ('difference', L.DIFFERENCE, L.DIFFERENCE_LEGACY))
    for name, mode, legacy in modes:
        emit(mode_image(mode), 'mode-' + name)
        emit(mode_image(legacy), 'mode-' + name + '-legacy')
    emit(mode_image(L.MULTIPLY, 60.0), 'mode-multiply-60')
    emit(mode_image(L.LCH_HUE), 'mode-unsupported')

    # --- groups --------------------------------------------------------
    def child(image, group, name, pos, x, y, w, h, c, **kw):
        lay = add_layer(image, name, W, H, parent=group, pos=pos, **kw)
        lay.set_offsets(0, 0)
        rect(image, lay, x, y, w, h, c)
        return lay

    image = new_image()
    background(image)
    grp = Gimp.GroupLayer.new(image, 'group')
    image.insert_layer(grp, None, 0)
    grp.set_opacity(80.0)
    child(image, grp, 'c-bottom', 0, 10, 10, 90, 60, color(220, 40, 40))
    child(image, grp, 'c-top', 0, 50, 30, 90, 60, color(40, 60, 220))
    emit(image, 'group-basic')

    image = new_image()
    background(image)
    outer = Gimp.GroupLayer.new(image, 'outer')
    image.insert_layer(outer, None, 0)
    inner = Gimp.GroupLayer.new(image, 'inner')
    image.insert_layer(inner, outer, 0)
    child(image, inner, 'inner-normal', 0, 10, 10, 80, 50, color(220, 160, 40))
    child(image, inner, 'inner-multiply', 0, 40, 30, 90, 60, color(60, 160, 220),
          mode=Gimp.LayerMode.MULTIPLY)
    child(image, outer, 'outer-normal', 0, 100, 5, 40, 40, color(40, 200, 90))
    emit(image, 'group-nested')

    image = new_image()
    background(image)
    grp = Gimp.GroupLayer.new(image, 'group')
    image.insert_layer(grp, None, 0)
    child(image, grp, 'c-bottom', 0, 10, 10, 90, 60, color(220, 40, 40))
    child(image, grp, 'c-top', 0, 50, 30, 90, 60, color(40, 60, 220))
    mask = grp.create_mask(Gimp.AddMaskType.WHITE)
    grp.add_mask(mask)
    gradient(mask, color(0, 0, 0), color(255, 255, 255), 0, 0, W, 0)
    emit(image, 'group-mask')

    image = new_image()
    background(image)
    grp = Gimp.GroupLayer.new(image, 'passthrough')
    image.insert_layer(grp, None, 0)
    grp.set_mode(Gimp.LayerMode.PASS_THROUGH)
    child(image, grp, 'screen-child', 0, 20, 20, 110, 60, color(150, 90, 200),
          mode=Gimp.LayerMode.SCREEN)
    emit(image, 'group-passthrough')

    image = new_image()
    background(image)
    grp = Gimp.GroupLayer.new(image, 'group')
    image.insert_layer(grp, None, 0)
    child(image, grp, 'bottom-multiply', 0, 10, 10, 120, 70, color(230, 140, 90),
          mode=Gimp.LayerMode.MULTIPLY)
    child(image, grp, 'top-normal', 0, 60, 30, 70, 60, color(40, 160, 200))
    emit(image, 'group-bottom-multiply')

    # --- large ---------------------------------------------------------
    big = Gimp.Image.new(5000, 4000, Gimp.ImageBaseType.RGB)
    bg = Gimp.Layer.new(big, 'background', 5000, 4000, Gimp.ImageType.RGB_IMAGE,
                        100.0, Gimp.LayerMode.NORMAL)
    big.insert_layer(bg, None, 0)
    set_fg(color(240, 240, 235))
    bg.edit_fill(Gimp.FillType.FOREGROUND)
    fg = Gimp.Layer.new(big, 'rects', 5000, 4000, Gimp.ImageType.RGBA_IMAGE,
                        100.0, Gimp.LayerMode.NORMAL)
    big.insert_layer(fg, None, 0)
    fg.fill(Gimp.FillType.TRANSPARENT)
    rect(big, bg, 0, 0, 2500, 2000, color(60, 90, 160))
    rect(big, fg, 500, 400, 2000, 1500, color(200, 60, 60))
    rect(big, fg, 2600, 2100, 2000, 1500, color(60, 170, 90))
    rect(big, fg, 4300, 100, 600, 300, color(240, 200, 40))
    emit(big, 'large', png=False)


try:
    main()
    log('done')
except Exception:
    print('FIXTURE-ERROR:\n' + traceback.format_exc(), flush=True)
