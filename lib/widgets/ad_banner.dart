import 'package:flutter/material.dart';

import '../api_service.dart';
import '../models/ad.dart';
import '../theme/app_theme.dart';

/// Construit l'image d'une publicité (injectable dans les tests).
typedef AdImageBuilder =
    Widget Function(BuildContext context, Ad ad, String imageUrl);

/// Bloc publicitaire compact affiché dans WinnerLife.
///
/// Rien n'est rendu si la liste est vide. Chaque publicité associe une image
/// optionnelle et un texte ; si l'image est absente ou échoue au chargement,
/// seul le texte reste affiché. Plusieurs publicités défilent horizontalement.
class AdBanner extends StatelessWidget {
  const AdBanner({super.key, required this.ads, this.imageBuilder});

  final List<Ad> ads;
  final AdImageBuilder? imageBuilder;

  @override
  Widget build(BuildContext context) {
    if (ads.isEmpty) return const SizedBox.shrink();
    if (ads.length == 1) {
      final ad = ads.first;
      return SizedBox(
        key: const Key('ad-banner'),
        height: _AdCard.height,
        child: _AdCard(
          key: Key('ad-card-${ad.id}'),
          ad: ad,
          imageBuilder: imageBuilder,
        ),
      );
    }
    return _AdCarousel(
      key: const Key('ad-banner'),
      ads: ads,
      imageBuilder: imageBuilder,
    );
  }
}

class _AdCarousel extends StatefulWidget {
  const _AdCarousel({super.key, required this.ads, this.imageBuilder});

  final List<Ad> ads;
  final AdImageBuilder? imageBuilder;

  @override
  State<_AdCarousel> createState() => _AdCarouselState();
}

class _AdCarouselState extends State<_AdCarousel> {
  final PageController _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: _AdCard.height,
          child: PageView.builder(
            controller: _controller,
            itemCount: widget.ads.length,
            onPageChanged: (value) => setState(() => _index = value),
            itemBuilder: (context, index) {
              final ad = widget.ads[index];
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _AdCard(
                  key: Key('ad-card-${ad.id}'),
                  ad: ad,
                  imageBuilder: widget.imageBuilder,
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.ads.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == _index ? 18 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: i == _index
                      ? colors.primary
                      : colors.primary.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _AdCard extends StatefulWidget {
  const _AdCard({super.key, required this.ad, this.imageBuilder});

  static const double height = 148;

  final Ad ad;
  final AdImageBuilder? imageBuilder;

  @override
  State<_AdCard> createState() => _AdCardState();
}

class _AdCardState extends State<_AdCard> {
  bool _imageFailed = false;

  @override
  void didUpdateWidget(covariant _AdCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ad.imagePath != widget.ad.imagePath) {
      _imageFailed = false;
    }
  }

  void _markImageFailed() {
    if (_imageFailed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_imageFailed) setState(() => _imageFailed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ad = widget.ad;
    final imagePath = ad.imagePath;
    final showImage =
        imagePath != null && imagePath.isNotEmpty && !_imageFailed;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colors.primaryContainer.withValues(alpha: 0.55),
            colors.surface,
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.primary.withValues(alpha: 0.22)),
        boxShadow: [
          BoxShadow(
            color: colors.primary.withValues(alpha: 0.08),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (showImage) ...[
              SizedBox(
                width: 92,
                height: double.infinity,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: _buildImage(ad, imagePath),
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.campaign_rounded,
                        size: 13,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          'PUBLICITÉ',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.primary,
                            fontSize: 8.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.1,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    ad.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.cream,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Flexible(
                    child: Text(
                      ad.body,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImage(Ad ad, String imagePath) {
    final url = '${ApiService.baseUrl}$imagePath';
    final builder = widget.imageBuilder;
    if (builder != null) {
      return KeyedSubtree(
        key: Key('ad-image-${ad.id}'),
        child: builder(context, ad, url),
      );
    }
    return Image.network(
      url,
      key: Key('ad-image-${ad.id}'),
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) {
        _markImageFailed();
        return const SizedBox.shrink();
      },
    );
  }
}
