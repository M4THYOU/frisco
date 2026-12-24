#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

#include "Vision.h"
using namespace std;
namespace {
// Work at half resolution. The integral image makes glint selection independent
// of a previous pupil estimate, including immediately after a blink.
constexpr int W = 320, H = 240, S = W + 1;
inline double mean(const int* q, int r) {
  return (q[(r + 1) * S + r + 1] - q[-r * S + r + 1] - q[(r + 1) * S - r] +
          q[-r * S - r]) /
         double((2 * r + 1) * (2 * r + 1));
}

vector<int> summedArea(const uint8_t* a) {
  vector<int> sat((W + 1) * (H + 1));
  for (int j = 0; j < H; j++) {
    int row = 0;
    for (int i = 0; i < W; i++) {
      row += a[j * W + i];
      sat[(j + 1) * S + i + 1] = sat[j * S + i + 1] + row;
    }
  }
  return sat;
}

bool reflection(const uint8_t* a, const int* sat, double* o) {
  double best = 0;
  int x = 0, y = 0;
  for (int v = 22; v < H - 22; v++) {
    for (int u = 22; u < W - 22; u++) {
      if (a[v * W + u] < 155) continue;
      auto q = &sat[v * S + u];
      double hot = mean(q, 2);
      if (hot < 140) continue;
      double bg = mean(q, 8);
      if (hot - bg < 32) continue;
      double halo = mean(q, 22);
      double score = hot - .8 * bg - .36 * halo;
      if (score > best) {
        x = u;
        y = v;
        best = score;
      }
    }
  }
  if (best == 0) return false;
  int mn = 255, mx = 0;
  for (int j = y - 7; j <= y + 7; j++)
    for (int i = x - 7; i <= x + 7; i++) {
      int c = a[j * W + i];
      mn = min(mn, c);
      mx = max(mx, c);
    }
  double w = 0, px = 0, py = 0;
  for (int j = y - 7; j <= y + 7; j++)
    for (int i = x - 7; i <= x + 7; i++) {
      double l = max(0., a[j * W + i] - (mn + .65 * (mx - mn)));
      w += l;
      px += l * i;
      py += l * j;
    }
  if (w < 1) return false;
  o[0] = px * 2 / w + 1;
  o[1] = py * 2 / w + 1;
  o[2] = best;
  o[3] = w;
  o[4] = mean(&sat[y * S + x], 2) - .8 * mean(&sat[y * S + x], 8);
  return true;
}
struct Image {
  const uint8_t* a;
  double at(double x, double y) const {
    x = clamp(x, 0., W - 1.01);
    y = clamp(y, 0., H - 1.01);
    int ix = int(x), iy = int(y);
    auto* p = a + W * iy + ix;
    return (p[0] + (x - ix) * (p[1] - p[0])) * (1. - (y - iy)) +
           (p[W] + (x - ix) * (p[W + 1] - p[W])) * (y - iy);
  }
};
// Normal equations for translation and three independent ellipse shape terms.
struct System {
  double a[5][6] = {};
  void add(double w, const double z[6]) {
    for (int j = 0; j < 5; j++)
      for (int k = 0; k < 6; k++) a[j][k] += w * z[j] * z[k];
  }
  void solve(double* p) {
    for (int i = 0; i < 5; i++) {
      double d = a[i][i];
      if (d < 1e-8) return;
      for (int k = i; k < 6; k++) a[i][k] /= d;
      for (int j = 0; j < 5; j++)
        if (j != i) {
          double b = a[j][i];
          for (int k = i; k < 6; k++) a[j][k] -= a[i][k] * b;
        }
    }
    for (int j = 0; j < 5; j++) p[j] += a[j][5];
  }
};
struct Circle {
  static constexpr int n = 64;
  double x[n], y[n];
  Circle() {
    for (int i = 0; i < n; i++) {
      x[i] = cos(i * 2 * M_PI / n);
      y[i] = sin(i * 2 * M_PI / n);
    }
  }
};
static const Circle circ;

// Estimate the remaining vertical bias from how far the strongest contrast
// lies from the fitted rim. Sample the two vertical arcs independently. A
// weak or partly hidden arc should contribute very little to the adjustment.
double verticalBias(Image im, const double* p, int eye) {
  // Gaussian spatial prior at integer offsets, sigma 3 in half-size pixels.
  constexpr double prior[] = {1, .945959, .800737, .606531, .411112, .249352, .135335};
  double sum[2] = {}, weight[2] = {};
  for (int i = 0; i < circ.n; ++i) {
    double x = circ.x[i], y = circ.y[i];
    if (abs(y) < .5) continue;
    double u = p[0] + x * p[2] + y * p[4], v = p[1] + y * p[3] + x * p[4];
    double nx = x * p[3] - y * p[4], ny = y * p[2] - x * p[4];
    double norm = sqrt(nx * nx + ny * ny);
    nx /= norm;
    ny /= norm;
    // Reuse the 19 samples for 13 overlapping six-pixel contrasts.
    double row[19];
    for (int k = -9; k <= 9; ++k) row[k + 9] = im.at(u + k * nx, v + k * ny);
    double mass = 0, moment = 0, peak = 0;
    for (int k = -6; k <= 6; ++k) {
      double a = row[k + 6], b = row[k + 12];
      double g = clamp(b - a, 0., 85.) * clamp((160. - a) / 55., 0., 1.) *
                 clamp((245. - b) / 28., .05, 1.);
      peak = max(peak, g);
      double w = g * g;
      w *= w * prior[abs(k)];
      mass += w;
      moment += w * k;
    }
    if (peak <= 6 || mass <= 0) continue;
    double delta = 2 * moment / mass;
    double c = min(1., (peak - 6.) / 32.);
    double y2 = y * y, y4 = y2 * y2;
    double w = y4 * y4 * y2 * c * c / (1. + delta * delta / 49.);
    int side = y < 0;
    sum[side] += w * delta;
    weight[side] += w;
  }
  // The existing vertical feature is center + .72 * radius, i.e. 86% lower
  // and 14% upper tangent. Camera 1 sees the lower arc less consistently.
  double lower = sum[0] / max(1., weight[0]), upper = sum[1] / max(1., weight[1]);
  // Limit the change to 0.9 or 1.8 full-resolution sensor pixels.
  return (eye ? .60 : .30) * clamp(.86 * lower - .14 * upper, -3., 3.);
}

void iris(const uint8_t* a, int eye, const double* g, double* out) {
  Image im{a};
  double gx = (g[0] - 1) * .5, gy = (g[1] - 1) * .5;
  // Parameterize the iris boundary as the center plus a symmetric positive
  // matrix times a point on the unit circle. Start near the primary reflection.
  double p[5] = {gx + (eye ? 6 : -8), gy - 6, 38, 34, 0};
  for (int t = 0; t < 6; t++) {
    System sol;
    double wsum = 0, sq = 0;
    constexpr double s[] = {13, 9, 6, 4.5, 3.5, 2.8};
    double margin = s[t];
    int k = int(1.85 * margin);
    double step = t < 2 ? 5.0 : t < 4 ? 4 : 3.5;
    double w0 = t < 2 ? 3 : .8;
    sol.a[0][0] = sol.a[1][1] = .05;
    sol.a[2][2] = sol.a[3][3] = sol.a[4][4] = w0;
    sol.a[2][5] = w0 * (38 - p[2]);
    sol.a[3][5] = w0 * (34 - p[3]);
    sol.a[4][5] = w0 * (-p[4]);
    for (int i = 0; i < circ.n; i++) {
      double x = circ.x[i], y = circ.y[i], u = p[0] + x * p[2] + y * p[4],
             v = p[1] + y * p[3] + x * p[4];
      // Search along the outward normal. Only a dark-to-light transition
      // supports the limbus. Bounded weights limit eyelids and specular spots.
      double nx = x * p[3] - y * p[4], ny = y * p[2] - x * p[4];
      double norm = sqrt(nx * nx + ny * ny);
      nx /= norm;
      ny /= norm;
      double best = 0, delta = 0, mass = 0, sum = 0;
      for (int j = -k; j <= k; j++) {
        double xx = u + j * nx, yy = v + j * ny;
        double inside = im.at(xx - step * nx, yy - step * ny),
               outside = im.at(xx + step * nx, yy + step * ny);
        double grad = outside - inside;
        if (grad < 6 || inside > 150) continue;
        double grad0 = clamp(grad, 0., 85.) *
                       clamp((160. - inside) * .018, .0, 1.) *
                       clamp((245. - outside) * .036, .05, 1.);
        double score = grad0 / (1 + .42 * j * j / (margin * margin));
        if (score > best) {
          best = score;
          delta = j;
        }
        double w = score * score;
        w *= w;
        mass += w;
        sum += j * w;
      }
      if (mass < .001) continue;
      if (t >= 1) delta = sum / mass;
      double w = clamp((best - 6.) / 32., 0., 1.);
      w *= w / (1 + delta * delta / (margin * margin));
      double z[] = {nx, ny, x * nx, y * ny, y * nx + x * ny, delta};
      sol.add(w, z);
      wsum += w;
      sq += w * delta * delta;
    }
    sol.solve(p);
    p[2] = clamp(p[2], 24., 48.);
    p[3] = clamp(p[3], 21., 46.);
    p[4] = clamp(p[4], -10., 10.);
    out[5] = wsum;
    out[6] = sqrt(sq / (wsum + 1e-5));
  }
  out[0] = p[0] * 2 + 1;
  out[1] = p[1] * 2 + 1 - verticalBias(im, p, eye);
  for (int i = 2; i < 5; i++) out[i] = p[i] * 2;
}

#include "DayIris.inc"

int detectEye(const uint8_t* base, int stride, int step, int rotated, int camera,
              double* out, uint8_t* profile, bool automatic, double* primary) {
  if (!base || !out || (step != 1 && step != 4) || stride < 640 * step ||
      (camera != 1 && camera != 2))
    return 0;
  vector<uint8_t> a(W * H);
  for (int y = 0; y < H; y++) {
    auto row = base + 2 * y * stride;
    for (int x = 0; x < W; x++) {
      auto p = row + 2 * x * step;
      int k = W * y + x;
      a[rotated ? W * H - 1 - k : k] =
          (p[0] + p[step] + p[stride] + p[stride + step] + 2) / 4;
    }
  }
  auto sat = summedArea(a.data());
  if (automatic) {
    if (!adaptiveIris(a.data(), sat.data(), camera - 1, out, primary)) return 0;
  } else {
    if (!reflection(a.data(), sat.data(), out)) return 0;
    iris(a.data(), camera - 1, out, out + 5);
  }
  // Use the same upright, half-size plane as the iris fit. Average before
  // the data leaves this function. No full crop is needed for tracking.
  if (profile && camera == 2) {
    constexpr int dx = EB_PROFILE_DX / 2, dy = EB_PROFILE_DY / 2;
    static_assert(EB_PROFILE_X / 2 + dx * EB_PROFILE_WIDTH <= W);
    static_assert(EB_PROFILE_Y / 2 + dy * EB_PROFILE_HEIGHT <= H);
    for (int j = 0; j < EB_PROFILE_HEIGHT; ++j)
      for (int i = 0; i < EB_PROFILE_WIDTH; ++i) {
        int sum = 0;
        for (int y = 0; y < dy; ++y) {
          int row = W * (EB_PROFILE_Y / 2 + dy * j + y);
          for (int x = 0; x < dx; ++x)
            sum += a[row + EB_PROFILE_X / 2 + dx * i + x];
        }
        profile[j * EB_PROFILE_WIDTH + i] = (sum + dx * dy / 2) / (dx * dy);
      }
  }
  return 1;
}

}  // namespace

int eb_eye(const uint8_t* base, int stride, int step, int rotated, int camera,
           double* out, uint8_t* profile) {
  return detectEye(base, stride, step, rotated, camera, out, profile, false, nullptr);
}

int eb_auto_eye(const uint8_t* base, int stride, int step, int rotated, int camera,
                double* out, uint8_t* profile, double* primary) {
  if (primary) fill_n(primary, EB_EYE_COUNT, 0.);
  return detectEye(base, stride, step, rotated, camera, out, profile, true, primary);
}
