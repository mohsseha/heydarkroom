#include "PanoGeometry.h"

#include <opencv2/core.hpp>
#include <opencv2/core/ocl.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/features.hpp>
#include <opencv2/stitching/detail/camera.hpp>
#include <opencv2/stitching/detail/matchers.hpp>
#include <opencv2/stitching/detail/motion_estimators.hpp>
#include <opencv2/stitching/detail/seam_finders.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>

#include <sys/mman.h>

namespace {

using cv::Mat;
using cv::detail::CameraParams;
using cv::detail::ImageFeatures;
using cv::detail::MatchesInfo;

constexpr double kConfidence = 1.0;

/// Gives OpenCV's big pictures their own pages, which go back to the system the moment they are freed.
/// malloc keeps hundreds of megabytes for later instead, and on the phone that counts against the app.
/// Adapted from OpenCV's own StdMatAllocator (matrix.cpp, Apache License 2.0), changed to use mmap for big ones.
class MappedPixels final : public cv::MatAllocator {
public:
    cv::UMatData *allocate(int dims, const int *sizes, int type, void *data0, size_t *step, cv::AccessFlag, cv::UMatUsageFlags) const override {
        size_t total = CV_ELEM_SIZE(type);
        for (int i = dims - 1; i >= 0; i--) {
            if (step) {
                if (data0 && step[i] != CV_AUTOSTEP) total = step[i];
                else step[i] = total;
            }
            total *= sizes[i];
        }
        auto *u = new cv::UMatData(this);
        u->size = total;
        if (data0) { u->data = u->origdata = static_cast<uchar *>(data0); u->flags |= cv::UMatData::USER_ALLOCATED; return u; }
        void *p = total < kBig ? cv::fastMalloc(total) : mmap(nullptr, total, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        if (p == MAP_FAILED) { delete u; CV_Error(cv::Error::StsNoMem, "no memory for a picture"); }
        u->data = u->origdata = static_cast<uchar *>(p);
        return u;
    }
    bool allocate(cv::UMatData *u, cv::AccessFlag, cv::UMatUsageFlags) const override { return u != nullptr; }
    void deallocate(cv::UMatData *u) const override {
        if (!u) return;
        if (!(u->flags & cv::UMatData::USER_ALLOCATED)) { if (u->size < kBig) cv::fastFree(u->origdata); else munmap(u->origdata, u->size); }
        delete u;
    }
private:
    static constexpr size_t kBig = 1 << 20;
};

std::vector<CameraParams> seeded(const std::vector<ImageFeatures> &features, const std::vector<double> &focals) {
    std::vector<CameraParams> cameras(features.size());
    for (size_t i = 0; i < cameras.size(); i++) {
        cameras[i].focal = focals[i];
        cameras[i].aspect = 1;
        cameras[i].ppx = features[i].img_size.width * 0.5;
        cameras[i].ppy = features[i].img_size.height * 0.5;
        cameras[i].R = Mat::eye(3, 3, CV_64F);
        cameras[i].t = Mat::zeros(3, 1, CV_64F);
    }
    return cameras;
}

/// Rotations (and the focal length, when `freeFocal`) that bring the matching features together.
bool adjust(const std::vector<ImageFeatures> &features, const std::vector<MatchesInfo> &pairs,
            std::vector<CameraParams> &cameras, bool seededFocal, bool freeFocal) {
    cv::detail::HomographyBasedEstimator estimate(seededFocal);
    if (!estimate(features, pairs, cameras)) return false;
    for (auto &c : cameras) {
        c.R.convertTo(c.R, CV_32F);
        if (!(c.focal > 0) || !std::isfinite(c.focal) || !cv::checkRange(c.R)) return false;
    }
    Mat mask = Mat::zeros(3, 3, CV_8U);
    mask.at<uchar>(0, 0) = freeFocal ? 1 : 0;
    cv::detail::BundleAdjusterReproj bundle;
    bundle.setConfThresh(kConfidence);
    bundle.setRefinementMask(mask);
    if (!bundle(features, pairs, cameras)) return false;
    for (auto &c : cameras) if (!(c.focal > 0) || !std::isfinite(c.focal) || !cv::checkRange(c.R)) return false;
    return true;
}

double median(std::vector<double> v) {
    std::sort(v.begin(), v.end());
    return v[v.size() / 2];
}

/// One point seen in two frames, measured from each frame's middle.
struct Seen { int i, j; cv::Vec2d p, q; };

/// A turn about an axis, by the axis's length in radians.
cv::Matx33d turn(const cv::Vec3d &v) {
    const double a = cv::norm(v);
    const cv::Matx33d K(0, -v[2], v[1], v[2], 0, -v[0], -v[1], v[0], 0);
    return cv::Matx33d::eye() + K * (a < 1e-9 ? 1 : std::sin(a) / a) + K * K * (a < 1e-9 ? 0.5 : (1 - std::cos(a)) / (a * a));
}

/// How the camera really was: how each frame turned, plus one focal length correction and one lens bend shared by all.
struct Rig {
    std::vector<cv::Matx33d> R;                         // frame to world
    std::vector<double> focal, reach;                   // reach = middle to corner
    double zoom = 1, bend = 0;                          // a point at u lands at u (1 + bend |u|^2 / reach^2)

    cv::Vec2d straighten(const cv::Vec2d &d, int i) const {
        const double k = bend / (reach[i] * reach[i]);
        cv::Vec2d u = d;
        for (int n = 0; n < 6; n++) u = d * (1 / std::max(0.5, 1 + k * u.dot(u)));
        return u;
    }
    /// Where a point of frame i should be in frame j, minus where it is.
    cv::Vec2d miss(const Seen &s) const {
        const cv::Vec2d u = straighten(s.p, s.i) * (1 / (focal[s.i] * zoom));
        const cv::Vec3d v = R[s.j].t() * (R[s.i] * cv::Vec3d(u[0], u[1], 1));
        if (v[2] < 0.05) return cv::Vec2d(1e3, 1e3);
        const cv::Vec2d w(v[0] / v[2] * focal[s.j] * zoom, v[1] / v[2] * focal[s.j] * zoom);
        return w * (1 + bend * w.dot(w) / (reach[s.j] * reach[s.j])) - s.q;
    }
    Rig moved(const std::vector<double> &by) const {
        Rig r = *this; const size_t n = R.size();
        for (size_t i = 1; i < n; i++) {
            r.R[i] = R[i] * turn(cv::Vec3d(by[3 * i - 3], by[3 * i - 2], by[3 * i - 1]));
        }
        r.zoom = zoom * std::exp(by[3 * n - 3]); r.bend = bend + by[3 * n - 2];
        return r;
    }
};

/// Least squares in which points that disagree (nearer things, moving things) fade out.
/// When the lens is `known`, its focal length is as good as fixed (one 5% wrong still joins cleanly). A hand that moves a little
/// looks almost the same as a longer lens: left free, real sets came out up to 23% too long, for no better a fit.
/// So these limits count for more the more points there are.
void refine(Rig &rig, const std::vector<Seen> &seen, bool known) {
    const int n = int(rig.R.size()), m = 3 * n - 1;
    constexpr double soft = 1.5;
    const double first = rig.zoom, firm = 1 + 0.5 * double(seen.size());
    const double zoomHold = known ? firm / (0.03 * 0.03) : 1 / (0.3 * 0.3), bendHold = firm / (0.04 * 0.04);
    auto cost = [&](const Rig &r) {
        double sum = zoomHold * std::pow(std::log(r.zoom / first), 2) + bendHold * r.bend * r.bend;
        for (const auto &s : seen) { const auto e = r.miss(s); sum += soft * soft * std::log1p(e.dot(e) / (soft * soft)); }
        return sum;
    };
    double now = cost(rig), damp = 1e-3;
    for (int round = 0; round < 25; round++) {
        cv::Mat A = cv::Mat::zeros(m, m, CV_64F), b = cv::Mat::zeros(m, 1, CV_64F);
        std::vector<Rig> up, down; std::vector<double> step(m);
        for (int k = 0; k < m; k++) {
            step[k] = k == m - 1 ? 1e-4 : 1e-5;
            std::vector<double> by(m, 0.0);
            by[k] = step[k]; up.push_back(rig.moved(by)); by[k] = -step[k]; down.push_back(rig.moved(by));
        }
        for (const auto &s : seen) {
            const auto e = rig.miss(s); const double w = 1 / (1 + e.dot(e) / (soft * soft));
            int which[8], count = 0;
            for (int f : {s.i, s.j}) if (f > 0) for (int a = 0; a < 3; a++) which[count++] = 3 * f - 3 + a;
            which[count++] = m - 2; which[count++] = m - 1;
            cv::Vec2d d[8];
            for (int a = 0; a < count; a++) d[a] = (up[which[a]].miss(s) - down[which[a]].miss(s)) * (0.5 / step[which[a]]);
            for (int a = 0; a < count; a++) {
                b.at<double>(which[a]) -= w * d[a].dot(e);
                for (int c = 0; c < count; c++) A.at<double>(which[a], which[c]) += w * d[a].dot(d[c]);
            }
        }
        A.at<double>(m - 2, m - 2) += zoomHold; b.at<double>(m - 2) -= zoomHold * std::log(rig.zoom / first);
        A.at<double>(m - 1, m - 1) += bendHold; b.at<double>(m - 1) -= bendHold * rig.bend;
        bool better = false;
        for (int tries = 0; tries < 6 && !better; tries++) {
            cv::Mat D = A.clone(), x;
            for (int k = 0; k < m; k++) D.at<double>(k, k) *= 1 + damp;
            if (!cv::solve(D, b, x, cv::DECOMP_CHOLESKY)) { damp *= 10; continue; }
            const Rig next = rig.moved(std::vector<double>(x.begin<double>(), x.end<double>()));
            const double then = cost(next);
            if (then < now) { better = true; const bool done = now - then < 1e-5 * now; rig = next; now = then; damp = std::max(damp / 10, 1e-9); if (done) return; }
            else damp *= 10;
        }
        if (!better) return;
    }
}

template <typename Body> int32_t guarded(Body body) {
    cv::ocl::setUseOpenCL(false);                       // Mac only; the phone has none, and it holds on to memory
    static MappedPixels pixels;
    cv::Mat::setDefaultAllocator(&pixels);
    try { return body(); }
    catch (const std::exception &e) { std::fprintf(stderr, "PanoGeometry: %s\n", e.what()); return PANO_ERROR; }
    catch (...) { return PANO_ERROR; }
}

} // namespace

int32_t pano_links(const PanoFrame *frames, int32_t count, int32_t *links) {
    return guarded([&]() -> int32_t {
        cv::setRNGSeed(1);
        auto sift = cv::SIFT::create(1500, 3, 0.01, 10, 1.6, true);
        auto contrast = cv::createCLAHE(3.0, cv::Size(8, 8));
        std::vector<ImageFeatures> features(count);
        for (int i = 0; i < count; i++) {
            Mat even, gray(frames[i].height, frames[i].width, CV_16UC1, const_cast<uint16_t *>(frames[i].gray));
            contrast->apply(gray, even);
            even.convertTo(even, CV_8U, 1.0 / 257);
            cv::detail::computeImageFeatures(sift, even, features[i]);
            features[i].img_idx = i;
        }
        std::vector<MatchesInfo> pairs;
        cv::detail::BestOf2NearestMatcher matcher(false, 0.3f, 6, 6, 1e9);
        matcher(features, pairs);
        matcher.collectGarbage();
        for (int i = 0; i < count; i++) for (int j = 0; j < count; j++) {
            const auto &m = pairs[i * count + j];
            links[i * count + j] = i != j && m.confidence > kConfidence ? m.num_inliers : 0;
        }
        return PANO_OK;
    });
}

int32_t pano_solve(const PanoFrame *frames, int32_t count, int32_t edge, int32_t points, PanoCamera *out, PanoReport *report, PanoStop stopped) {
    return guarded([&]() -> int32_t {
        const auto over = [&] { return stopped && stopped(); };
        const size_t n = count;
        *report = PanoReport{};
        cv::setRNGSeed(1);
        int64_t since = cv::getTickCount();
        const auto lap = [&](double &seconds) { const int64_t now = cv::getTickCount(); seconds = double(now - since) / cv::getTickFrequency(); since = now; };

        // Local contrast first, while there are still 16 bits: it is what makes soft backgrounds usable.
        auto sift = cv::SIFT::create(points, 3, 0.01, 10, 1.6, true);
        auto contrast = cv::createCLAHE(3.0, cv::Size(8, 8));
        std::vector<ImageFeatures> features(n);
        report->fewestPoints = INT32_MAX;
        for (size_t i = 0; i < n; i++) {
            if (over()) return PANO_STOPPED;
            Mat even, gray(frames[i].height, frames[i].width, CV_16UC1, const_cast<uint16_t *>(frames[i].gray));
            const double shrink = double(edge) / std::max(gray.cols, gray.rows);
            // The size is given, not the ratio: OpenCV would use the ratio as it is and round only the size, which puts points up to half a pixel out.
            if (shrink < 1) { Mat less; cv::resize(gray, less, cv::Size(cvRound(gray.cols * shrink), cvRound(gray.rows * shrink)), 0, 0, cv::INTER_AREA); gray = less; }
            contrast->apply(gray, even);
            even.convertTo(even, CV_8U, 1.0 / 257);
            cv::detail::computeImageFeatures(sift, even, features[i]);
            features[i].img_idx = int(i);
            // Back to the size of the frame. OpenCV puts whole numbers at pixel centres; everywhere else here they are pixel edges.
            const float x = float(frames[i].width) / gray.cols, y = float(frames[i].height) / gray.rows;
            for (auto &k : features[i].keypoints) k.pt = cv::Point2f((k.pt.x + 0.5f) * x, (k.pt.y + 0.5f) * y);
            features[i].img_size = cv::Size(frames[i].width, frames[i].height);
            report->fewestPoints = std::min(report->fewestPoints, int32_t(features[i].keypoints.size()));
        }
        lap(report->pointSeconds);
        if (report->fewestPoints < 20) return PANO_TOO_PLAIN;

        if (over()) return PANO_STOPPED;
        // The last argument matters: OpenCV's default of 3 throws away the STRONGEST matches.
        std::vector<MatchesInfo> pairs;
        cv::detail::BestOf2NearestMatcher matcher(false, 0.3f, 6, 6, 1e9);
        matcher(features, pairs);
        matcher.collectGarbage();
        lap(report->pairSeconds);

        if (over()) return PANO_STOPPED;
        // Every frame must be tied in. OpenCV's own Stitcher quietly drops the ones that aren't.
        std::vector<size_t> group(n);
        for (size_t i = 0; i < n; i++) group[i] = i;
        report->weakestLink = INT32_MAX;
        for (size_t i = 0; i < n; i++) {
            int32_t best = 0;
            for (size_t j = 0; j < n; j++) {
                if (i == j || pairs[i * n + j].confidence < kConfidence) continue;
                best = std::max(best, int32_t(pairs[i * n + j].num_inliers));
                const size_t from = group[j], to = group[i];
                for (auto &g : group) if (g == from) g = to;
            }
            report->weakestLink = std::min(report->weakestLink, best);
        }
        for (size_t i = 1; i < n; i++) if (group[i] != group[0]) return PANO_NOT_CONNECTED;

        std::vector<double> focals(n);
        bool known = true;
        for (size_t i = 0; i < n; i++) { focals[i] = frames[i].focal; known = known && focals[i] > 0; }

        // All frames came from the same lens, so without a focal length in the files one is found for all of them.
        std::vector<CameraParams> cameras = seeded(features, focals);
        if (!known) {
            if (!adjust(features, pairs, cameras, false, true)) return PANO_NO_SOLUTION;
            std::vector<double> found;
            for (size_t i = 0; i < n; i++) found.push_back(cameras[i].focal / std::max(frames[i].width, frames[i].height));
            for (size_t i = 0; i < n; i++) focals[i] = median(found) * std::max(frames[i].width, frames[i].height);
        }
        cameras = seeded(features, focals);
        if (!adjust(features, pairs, cameras, true, false)) return PANO_NO_SOLUTION;

        // OpenCV's answer is the starting point. It knows nothing of lens bend, and lets nearby things pull it off.
        Rig rig;
        for (size_t i = 0; i < n; i++) {
            Mat R; cameras[i].R.convertTo(R, CV_64F);
            rig.R.push_back(cv::Matx33d(R)); rig.focal.push_back(cameras[i].focal);
            rig.reach.push_back(std::hypot(frames[i].width, frames[i].height) / 2);
        }
        std::vector<Seen> seen, agreed;
        for (size_t i = 0; i < n; i++) for (size_t j = i + 1; j < n; j++) {
            const auto &pair = pairs[i * n + j];
            if (pair.confidence < kConfidence) continue;
            std::vector<Seen> usable;
            for (size_t k = 0; k < pair.matches.size(); k++) {
                const auto p = features[i].keypoints[pair.matches[k].queryIdx].pt, q = features[j].keypoints[pair.matches[k].trainIdx].pt;
                const Seen s{int(i), int(j), {p.x - frames[i].width * 0.5, p.y - frames[i].height * 0.5}, {q.x - frames[j].width * 0.5, q.y - frames[j].height * 0.5}};
                if (pair.inliers_mask[k]) { agreed.push_back(s); usable.push_back(s); }
                else if (cv::norm(rig.miss(s)) < 12) usable.push_back(s);
            }
            const size_t step = usable.size() / 1500 + 1;                    // plenty, and quick
            for (size_t k = 0; k < usable.size(); k += step) seen.push_back(usable[k]);
        }
        refine(rig, seen, known);
        double sum = 0;
        for (const auto &s : agreed) { const auto e = rig.miss(s); sum += e.dot(e); }
        report->rms = agreed.empty() ? 0 : std::sqrt(sum / agreed.size());
        for (size_t i = 0; i < n; i++) {
            for (int k = 0; k < 9; k++) out[i].R[k] = rig.R[i](k / 3, k % 3);
            out[i].focal = rig.focal[i] * rig.zoom;
            out[i].bend = rig.bend;
        }
        lap(report->turnSeconds);
        return PANO_OK;
    });
}

int32_t pano_seams(PanoLayer *layers, int32_t count) {
    return guarded([&]() -> int32_t {
        std::vector<cv::UMat> images(count), masks(count);
        std::vector<cv::Point> corners(count);
        for (int32_t i = 0; i < count; i++) {
            const auto &l = layers[i];
            Mat(l.height, l.width, CV_32FC3, l.rgb).convertTo(images[i], CV_32F, 255);   // the cut costs assume 0...255
            Mat(l.height, l.width, CV_8UC1, l.mask).copyTo(masks[i]);
            corners[i] = cv::Point(l.x, l.y);
        }
        cv::detail::GraphCutSeamFinder finder(cv::detail::GraphCutSeamFinderBase::COST_COLOR);
        finder.find(images, corners, masks);
        for (int32_t i = 0; i < count; i++) masks[i].copyTo(Mat(layers[i].height, layers[i].width, CV_8UC1, layers[i].mask));
        return PANO_OK;
    });
}

int32_t pano_check(const float *a, const float *b, int32_t width, int32_t height, PanoSpot *spots, int32_t count) {
    return guarded([&]() -> int32_t {
        const Mat first(height, width, CV_32FC1, const_cast<float *>(a)), second(height, width, CV_32FC1, const_cast<float *>(b));
        const int half = PANO_SPOT_HALF, search = PANO_SPOT_SEARCH;
        for (int32_t i = 0; i < count; i++) {
            auto &s = spots[i];
            const cv::Rect inner(s.x - half, s.y - half, half * 2, half * 2);
            const cv::Rect outer(inner.x - search, inner.y - search, inner.width + 2 * search, inner.height + 2 * search);
            if ((outer & cv::Rect(0, 0, width, height)) != outer) return PANO_ERROR;
            Mat want, wide; const cv::Rect same(search, search, inner.width, inner.height);
            cv::GaussianBlur(first(inner), want, cv::Size(0, 0), 1, 1, cv::BORDER_REFLECT);
            cv::GaussianBlur(second(outer), wide, cv::Size(0, 0), 1, 1, cv::BORDER_REFLECT);
            const Mat have = wide(same);
            cv::Scalar mean, spread; cv::meanStdDev(want, mean, spread);
            s.contrast = float(spread[0]);

            // A step in tone right at the cut.
            const cv::Rect middle(half - 4, half - 4, 8, 8);
            s.step = float(cv::mean(want(middle))[0] - cv::mean(have(middle))[0]);

            // Which way do the edges run here, and do they all run the same way?
            auto edges = [](const Mat &m, double &xx, double &xy, double &yy) {
                Mat gx, gy; cv::Sobel(m, gx, CV_32F, 1, 0, 3, 1.0 / 8); cv::Sobel(m, gy, CV_32F, 0, 1, 3, 1.0 / 8);
                xx = gx.dot(gx) / m.total(); xy = gx.dot(gy) / m.total(); yy = gy.dot(gy) / m.total();
            };
            double ax, ab, ay, bx, bb, by; edges(want, ax, ab, ay); edges(have, bx, bb, by);
            const double xx = ax + bx, xy = ab + bb, yy = ay + by, root = std::hypot(xx - yy, 2 * xy);
            s.sharpFirst = float(std::sqrt(ax + ay)); s.sharpSecond = float(std::sqrt(bx + by));
            s.oneWay = float(root / std::max(xx + yy, 1e-12));
            const double angle = 0.5 * std::atan2(2 * xy, xx - yy), nx = std::cos(angle), ny = std::sin(angle);

            // Sliding across the edges: how far off is the best fit?
            Mat score; cv::matchTemplate(wide, want, score, cv::TM_CCOEFF_NORMED);
            auto at = [&](double t) {
                const double x = std::clamp(search + t * nx, 0.0, 2.0 * search), y = std::clamp(search + t * ny, 0.0, 2.0 * search);
                const int l = std::min(int(x), 2 * search - 1), u = std::min(int(y), 2 * search - 1); const double fx = x - l, fy = y - u;
                return (1 - fy) * ((1 - fx) * score.at<float>(u, l) + fx * score.at<float>(u, l + 1)) + fy * ((1 - fx) * score.at<float>(u + 1, l) + fx * score.at<float>(u + 1, l + 1));
            };
            s.matchHere = float(at(0)); s.matchBest = s.matchHere; s.shift = 0;
            for (double t = -search; t <= search; t += 0.25) if (at(t) > s.matchBest) { s.matchBest = float(at(t)); s.shift = float(t); }
        }
        return PANO_OK;
    });
}

int32_t pano_tilt(const uint8_t *gray, int32_t width, int32_t height, double *degrees, double *strength) {
    return guarded([&]() -> int32_t {
        const Mat picture(height, width, CV_8UC1, const_cast<uint8_t *>(gray));
        std::vector<cv::Vec4f> lines; cv::createLineSegmentDetector(cv::LSD_REFINE_STD)->detect(picture, lines);
        const double edge = std::max(width, height);
        struct Vote { double angle, weight; }; std::vector<Vote> votes;
        for (const auto &l : lines) {
            const double dx = l[2] - l[0], dy = l[3] - l[1], length = std::hypot(dx, dy); if (length < edge * 0.03) continue;
            const double a = std::atan2(dy, dx) * 180 / CV_PI, off = a - 90 * std::round(a / 90);          // from level or upright, whichever is nearer
            if (std::abs(off) < 15) votes.push_back({off, std::pow(length, 1.5)});          // a few long edges count for more than many short ones
        }
        *degrees = 0; double most = 0;
        for (int i = -120; i <= 120; i++) {
            double sum = 0; for (const auto &v : votes) { const double d = (v.angle - i * 0.1) / 0.5; sum += v.weight * std::exp(-d * d); }
            if (sum > most) { most = sum; *degrees = i * 0.1; }
        }
        *strength = most / std::pow(edge, 1.5);
        return PANO_OK;
    });
}

int32_t pano_sky(const float *rgb, int32_t width, int32_t height, uint8_t *mask, int32_t *x, int32_t *y) {
    return guarded([&]() -> int32_t {
        const Mat light(height, width, CV_32FC3, const_cast<float *>(rgb)); Mat bright(height, width, CV_32F), could(height, width, CV_32F);
        std::vector<float> top;
        for (int r = 0; r < height; r++) for (int c = 0; c < width; c++) {
            const auto &p = light.at<cv::Vec3f>(r, c); const float v = std::log2(std::max(0.21f * p[0] + 0.72f * p[1] + 0.07f * p[2], 0.f) + 0.004f);
            bright.at<float>(r, c) = v; if (r < height * 0.6) top.push_back(v);
        }
        std::nth_element(top.begin(), top.begin() + top.size() * 95 / 100, top.end()); const float most = top[top.size() * 95 / 100];
        for (int r = 0; r < height; r++) for (int c = 0; c < width; c++) {
            const auto &p = light.at<cv::Vec3f>(r, c); const float blue = std::log2(std::max(p[2], 0.f) + 0.004f) - std::log2(std::max(p[0], 0.f) + 0.004f);
            could.at<float>(r, c) = std::clamp((bright.at<float>(r, c) - (most - 1.3f)) / 0.8f, 0.f, 1.f) * std::clamp((blue + 0.6f) / 0.3f, 0.f, 1.f);
        }
        // The widest smooth piece, sooner one higher up.
        Mat gx, gy; cv::Sobel(bright, gx, CV_32F, 1, 0, 3, 0.25); cv::Sobel(bright, gy, CV_32F, 0, 1, 3, 0.25);
        Mat smooth = (could > 0.5f) & (cv::abs(gx) < 0.25f) & (cv::abs(gy) < 0.25f), room, framed;
        cv::copyMakeBorder(smooth, framed, 1, 1, 1, 1, cv::BORDER_CONSTANT, cv::Scalar(0)); cv::distanceTransform(framed, room, 2, 5);
        double widest = 0; *x = width / 2; *y = height / 10;
        for (int r = 0; r < height; r++) for (int c = 0; c < width; c++) {
            const double v = room.at<float>(r + 1, c + 1) * std::pow(1 - double(r) / height, 0.7); if (v > widest) { widest = v; *x = c; *y = r; }
        }
        // Pieces between branches belong together. Bright things that don't reach up aren't sky.
        const int reach = int(std::max(width, height) * 0.012) | 1;
        Mat hard = could > 0.5f, closed, label, facts, middle; cv::morphologyEx(hard, hard, cv::MORPH_OPEN, Mat::ones(2, 2, CV_8U));
        cv::morphologyEx(hard, closed, cv::MORPH_CLOSE, cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(2 * reach + 1, 2 * reach + 1)));
        const int count = cv::connectedComponentsWithStats(closed, label, facts, middle, 8);
        std::vector<float> keep(count, 0); for (int i = 1; i < count; i++) keep[i] = facts.at<int>(i, cv::CC_STAT_AREA) > width * height * 0.004 && facts.at<int>(i, cv::CC_STAT_TOP) < height * 0.35;
        Mat kept(height, width, CV_32F); for (int r = 0; r < height; r++) for (int c = 0; c < width; c++) kept.at<float>(r, c) = keep[label.at<int>(r, c)];
        cv::dilate(kept, kept, Mat::ones(reach, reach, CV_8U)); cv::GaussianBlur(kept, kept, cv::Size(0, 0), reach / 2.0);
        for (int r = 0; r < height; r++) for (int c = 0; c < width; c++) mask[r * width + c] = uint8_t(std::lround(255 * could.at<float>(r, c) * kept.at<float>(r, c)));
        return PANO_OK;
    });
}
