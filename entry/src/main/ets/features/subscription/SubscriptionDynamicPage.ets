import { VideoItem, SearchChannelItem } from 'youtube_core';
import { AppLog } from '../../common/AppLog';
import { TITLE_BAR_HEIGHT } from '../../common/components/MediaCardTokens';
import { SubscriptionUser } from '../../common/SubscriptionModel';
import { SubscriptionFeedItem, SubscriptionFeedStore } from '../../common/SubscriptionFeedStore';
import { SubscriptionFeedService } from './SubscriptionFeedService';
import { SubscriptionManagePage } from './SubscriptionManagePage';
import { SubscriptionScrollCoordinator } from './SubscriptionScrollCoordinator';
import { ChannelInfoService, ChannelProfile } from '../user/ChannelInfoService';
import { FeedServiceProvider } from '../../common/FeedServiceProvider';
import { PreferencesStore } from '../../common/PreferencesStore';
import { LocalStore } from '../../common/LocalStore';
import { ActionHub } from '../../common/ActionHub';
import { MediaThumb } from '../../common/components/MediaThumb';
import { VideoItemContextMenu } from '../../common/components/VideoItemContextMenu';
import { UIConfig } from '../../common/AppState';
import { customAnimationUtil } from '../../common/AnimationUtil';
import { ThumbnailPlaceholder } from '../../common/ThumbnailPlaceholder';

const logger = AppLog.getInstance('SubscriptionDynamicPage');

@Component
export struct SubscriptionDynamicPage {
  @StorageProp('themePrimaryColor') themePrimary: string = '#E53935';
  @Consume('actionHub') actionHub: ActionHub = new ActionHub();
  @Consume('safeAreaTop') safeAreaTop: number = 0;
  @Consume('safeAreaBottom') safeAreaBottom: number = 0;
  @StorageLink('subscriptions') @Watch('onSubscriptionsChanged') subscriptions: SubscriptionUser[] = [];
  @StorageLink('subscriptionFeed') @Watch('onFeedChanged') feedItems: SubscriptionFeedItem[] = [];
  @StorageLink('uiConfig') uiConfig: UIConfig = new UIConfig();
  @State channelMap: Record<string, SearchChannelItem> = {};
  @State selectedChannelId: string = '';
  @State filteredItems: SubscriptionFeedItem[] = [];
  @State isRefreshing: boolean = false;
  @State isLoadingMore: boolean = false;
  @State showManageSheet: boolean = false;
  @State activeMenuVideoId: string = '';
  private refreshRunning: boolean = false;
  private channelNextToken: string | null = null;
  private channelVisitorData: string = '';
  private feedService: SubscriptionFeedService = new SubscriptionFeedService();
  private channelInfoService: ChannelInfoService = new ChannelInfoService();

  aboutToAppear(): void {
    this.loadProfiles();
    this.updateFilteredItems();
    if (this.feedService.isStale() && this.subscriptions.length > 0) {
      this.refreshFeed(false);
    }
  }

  private onSubscriptionsChanged(): void {
    this.loadProfiles();
  }

  private readAvatarCache(): Record<string, string> {
    try {
      const raw = PreferencesStore.getString('sub_avatar_cache', '{}');
      const parsed = JSON.parse(raw) as Record<string, string>;
      return parsed && typeof parsed === 'object' ? parsed : {};
    } catch (_e) {
      return {};
    }
  }

  private async saveAvatarCache(cache: Record<string, string>): Promise<void> {
    try {
      PreferencesStore.setString('sub_avatar_cache', JSON.stringify(cache));
      await PreferencesStore.flushPending();
    } catch (_e) {
      // ignore
    }
  }

  private async loadProfiles(): Promise<void> {
    const cachedAvatars = this.readAvatarCache();
    const nextMap: Record<string, SearchChannelItem> = {};
    const missingIds: string[] = [];

    // 1. 优先秒加载本地永久头像缓存（零网络请求）
    for (let i = 0; i < this.subscriptions.length; i++) {
      const item = this.subscriptions[i];
      const channelId = (item.channelId || '').trim();
      if (!channelId) continue;
      const savedUrl = cachedAvatars[channelId] || (item.avatarUrl && item.avatarUrl.startsWith('http') ? item.avatarUrl : '');
      if (savedUrl.length > 0) {
        const placeholder = item.thumbnailColor && item.thumbnailColor.length > 0
          ? item.thumbnailColor
          : ThumbnailPlaceholder.pickColor(channelId || item.displayName, i);
        nextMap[channelId] = new SearchChannelItem(
          i, channelId, item.displayName || channelId,
          item.subscriberText || '', item.videoCountText || '',
          savedUrl, item.description || '', placeholder
        );
        cachedAvatars[channelId] = savedUrl;
      } else {
        nextMap[channelId] = this.buildPlaceholder(item, i);
        missingIds.push(channelId);
      }
    }
    this.channelMap = nextMap;

    // 2. 仅对从未缓存过头像的新频道发起网络拉取，并立即 flush 落盘
    if (missingIds.length === 0) {
      return;
    }
    let cacheUpdated = false;
    const updatedMap: Record<string, SearchChannelItem> = {};
    Object.keys(this.channelMap).forEach((k) => { updatedMap[k] = this.channelMap[k]; });

    const tasks = this.subscriptions.map(async (item, index) => {
      const channelId = (item.channelId || '').trim();
      if (!channelId || missingIds.indexOf(channelId) < 0) {
        return;
      }
      try {
        const profile = await this.channelInfoService.fetchChannelProfile(channelId);
        if (profile && profile.avatarUrl && profile.avatarUrl.startsWith('http')) {
          updatedMap[channelId] = this.buildFromProfile(item, index, profile);
          cachedAvatars[channelId] = profile.avatarUrl;
          cacheUpdated = true;
        }
      } catch (_err) {
        // ignore
      }
    });
    await Promise.all(tasks);
    if (cacheUpdated) {
      this.channelMap = updatedMap;
      await this.saveAvatarCache(cachedAvatars);
    }
  }
  private buildPlaceholder(item: SubscriptionUser, colorSeed: number = 0): SearchChannelItem {
    const channelId = (item.channelId || '').trim();
    const name = item.displayName && item.displayName.length > 0 ? item.displayName : (channelId || 'Unknown');
    const placeholder = item.thumbnailColor && item.thumbnailColor.length > 0
      ? item.thumbnailColor
      : ThumbnailPlaceholder.pickColor(channelId || name, colorSeed);
    return new SearchChannelItem(
      colorSeed, channelId, name,
      item.subscriberText || '', item.videoCountText || '',
      item.avatarUrl || '', item.description || '', placeholder
    );
  }

  private buildFromProfile(item: SubscriptionUser, index: number, profile: ChannelProfile): SearchChannelItem {
    const channelId = (item.channelId || '').trim();
    const name = profile.name && profile.name.length > 0
      ? profile.name
      : (item.displayName && item.displayName.length > 0 ? item.displayName : channelId || 'Unknown');
    const placeholder = item.thumbnailColor && item.thumbnailColor.length > 0
      ? item.thumbnailColor
      : ThumbnailPlaceholder.pickColor(channelId || name, index);
    return new SearchChannelItem(
      index, channelId, name,
      profile.subscriberText || item.subscriberText || '',
      profile.videoCountText || item.videoCountText || '',
      profile.avatarUrl || item.avatarUrl || '',
      item.description || profile.description || '', placeholder
    );
  }
  private onFeedChanged(): void {
    if (!this.selectedChannelId) {
      this.updateFilteredItems();
    }
  }

  private updateFilteredItems(): void {
    if (!this.selectedChannelId) {
      this.filteredItems = this.feedItems.filter((it) => !it.isLive);
    }
  }

  private selectChannel(channelId: string): void {
    if (this.selectedChannelId === channelId) return;
    this.selectedChannelId = channelId;
    this.channelNextToken = null;
    this.channelVisitorData = '';
    try { SubscriptionScrollCoordinator.scroller.scrollToIndex(0, false); } catch (_e) {}
    if (!channelId) {
      this.updateFilteredItems();
    } else {
      this.filteredItems = this.feedItems.filter((it) => !it.isLive && it.channelId === channelId);
      this.loadChannelAllVideos(channelId, true);
    }
  }

  private mapVideoToFeedItem(v: VideoItem, fallbackChannelId: string): SubscriptionFeedItem {
    const cid = (v.channelId && v.channelId.length > 0) ? v.channelId : fallbackChannelId;
    const sub = this.subscriptions.find((s) => s.channelId === cid);
    const ch = this.channelMap[cid];
    const cname = (v.author && v.author.length > 0 && v.author !== 'Unknown')
      ? v.author
      : (ch?.name || sub?.displayName || cid || 'Unknown');
    return {
      videoId: v.videoId,
      title: v.title,
      channelId: cid,
      channelName: cname,
      channelAvatarUrl: ch?.avatarUrl || sub?.avatarUrl || v.channelAvatarUrl || '',
      thumbnailUrl: v.thumbnailUrl || '',
      viewCountText: v.viewCount || '',
      isLive: v.isLive,
      publishedTimeText: v.publishedTimeText || '',
      durationText: v.durationText || '',
      viewCountExact: '',
      uploadDateMs: 0,
      firstSeenMs: Date.now()
    };
  }

  private async loadChannelAllVideos(channelId: string, reset: boolean): Promise<void> {
    if (reset) {
      if (this.refreshRunning) return;
      this.refreshRunning = true;
      this.isRefreshing = true;
    } else {
      if (this.isLoadingMore || !this.channelNextToken) return;
      this.isLoadingMore = true;
    }
    try {
      const svc = FeedServiceProvider.getInstance().getChannelService();
      const res = reset
        ? await svc.fetchChannelVideosInitial(channelId, 1)
        : await svc.fetchChannelVideosNext(this.channelNextToken!, this.channelVisitorData, this.filteredItems.length + 1);
      if (this.selectedChannelId !== channelId) return;
      this.channelNextToken = res.nextPageToken;
      this.channelVisitorData = res.visitorData || this.channelVisitorData;
      const mapped = res.items
        .filter((it) => !it.isLive && !it.isShort)
        .map((it) => this.mapVideoToFeedItem(it, channelId));
      if (reset) {
        if (mapped.length > 0) this.filteredItems = mapped;
      } else if (mapped.length > 0) {
        const seen = new Set<string>(this.filteredItems.map((x) => x.videoId));
        this.filteredItems = this.filteredItems.concat(mapped.filter((x) => !seen.has(x.videoId)));
      }
    } catch (err) {
      logger.error('loadChannelAllVideos failed:', JSON.stringify(err));
    } finally {
      if (reset) {
        this.isRefreshing = false;
        this.refreshRunning = false;
      } else {
        this.isLoadingMore = false;
      }
    }
  }

  private async refreshFeed(force: boolean): Promise<void> {
    if (this.selectedChannelId && this.selectedChannelId.length > 0) {
      await this.loadChannelAllVideos(this.selectedChannelId, true);
      return;
    }
    if (this.refreshRunning) return;
    this.refreshRunning = true;
    this.isRefreshing = true;
    try {
      await this.feedService.refreshFeed(this.subscriptions, force);
      this.updateFilteredItems();
    } catch (err) {
      logger.error('refreshFeed failed:', JSON.stringify(err));
    } finally {
      this.isRefreshing = false;
      this.refreshRunning = false;
    }
  }

  private resolveChannelName(item: SubscriptionFeedItem): string {
    if (item.channelName && item.channelName.length > 0 && item.channelName !== 'Unknown') return item.channelName;
    const ch = this.channelMap[item.channelId];
    if (ch && ch.name) return ch.name;
    const sub = this.subscriptions.find((s) => s.channelId === item.channelId);
    return sub?.displayName || item.channelId || 'Unknown';
  }

  private resolveAvatar(channelId: string, fallbackUrl: string): string {
    const ch = this.channelMap[channelId];
    if (ch && ch.avatarUrl && ch.avatarUrl.length > 0) return ch.avatarUrl;
    const sub = this.subscriptions.find((s) => s.channelId === channelId);
    if (sub && sub.avatarUrl && sub.avatarUrl.length > 0) return sub.avatarUrl;
    return fallbackUrl || '';
  }

  private postSubtitle(item: SubscriptionFeedItem): string {
    const time = (item.publishedTimeText || '').trim();
    return time.length > 0 ? `${time} 投稿了视频` : '投稿了视频';
  }

  @Builder
  private ManageSheetBuilder() {
    Column() { SubscriptionManagePage() }
      .width('100%').height('100%').backgroundColor($r('app.color.yourtube_bg_page'))
  }

  @Builder
  private CardContextMenu(video: VideoItem) {
    VideoItemContextMenu({ video: video, onClose: () => { this.activeMenuVideoId = ''; } })
  }
  @Builder
  private LeftChannelRail() {
    Column() {
      List({ space: 14 }) {
        ListItem() {
          Column({ space: 5 }) {
            Stack({ alignContent: Alignment.Center }) {
              Circle({ width: 44, height: 44 })
                .fill(this.selectedChannelId === '' ? this.themePrimary : $r('app.color.yourtube_bg_surface'))
              SymbolGlyph($r('sys.symbol.square_grid_2x2'))
                .fontSize(20)
                .fontColor([this.selectedChannelId === '' ? Color.White : $r('app.color.yourtube_text_primary')])
            }
            .width(48).height(48).borderRadius(24)
            .border({ width: this.selectedChannelId === '' ? 2 : 0, color: this.themePrimary })

            Text('全部动态')
              .fontSize(11)
              .fontWeight(this.selectedChannelId === '' ? FontWeight.Medium : FontWeight.Regular)
              .fontColor(this.selectedChannelId === '' ? this.themePrimary : $r('app.color.yourtube_text_secondary'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .textAlign(TextAlign.Center).width('100%')
          }
          .width('100%').padding({ left: 4, right: 4 })
          .onClick(() => { this.selectChannel(''); })
        }

        ForEach(this.subscriptions, (item: SubscriptionUser) => {
          ListItem() {
            ChannelRailItem({
              channel: this.channelMap[item.channelId] ? this.channelMap[item.channelId] : this.buildPlaceholder(item),
              isSelected: this.selectedChannelId === item.channelId,
              themePrimary: this.themePrimary,
              onSelect: () => { this.selectChannel(item.channelId); }
            })
          }
        }, (item: SubscriptionUser) => item.channelId)
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
      .padding({ top: 10, bottom: 10 })

      Column({ space: 3 }) {
        Divider().color($r('app.color.yourtube_divider')).margin({ bottom: 4 })
        SymbolGlyph($r('sys.symbol.person_2')).fontSize(18).fontColor([$r('app.color.yourtube_text_secondary')])
        Text('管理').fontSize(10).fontColor($r('app.color.yourtube_text_secondary'))
      }
      .width('100%').padding({ top: 4, bottom: 8 })
      .onClick(() => { this.showManageSheet = true; })
    }
    .width(72).height('100%').backgroundColor($r('app.color.yourtube_player_info_bg'))
  }

  @Builder
  private DynamicCard(item: SubscriptionFeedItem) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        if (this.resolveAvatar(item.channelId, item.channelAvatarUrl).length > 0) {
          Image(this.resolveAvatar(item.channelId, item.channelAvatarUrl))
            .width(36).height(36).objectFit(ImageFit.Cover).borderRadius(18).clip(true)
            .backgroundColor($r('app.color.yourtube_icon_hint'))
            .onClick(() => { if (item.channelId) this.selectChannel(item.channelId); })
        } else {
          Circle({ width: 36, height: 36 }).fill($r('app.color.yourtube_icon_hint'))
            .onClick(() => { if (item.channelId) this.selectChannel(item.channelId); })
        }

        Column({ space: 2 }) {
          Text(this.resolveChannelName(item)).fontSize(14).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.yourtube_text_primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.postSubtitle(item)).fontSize(11).fontColor($r('app.color.yourtube_text_secondary'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1).alignItems(HorizontalAlign.Start)

        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.dot_grid_1x2')).fontSize(16).fontColor([$r('app.color.yourtube_text_secondary')])
        }
        .width(30).height(30).borderRadius(15)
        .bindContextMenu(this.activeMenuVideoId === item.videoId,
          this.CardContextMenu(SubscriptionFeedStore.toVideoItem(item)), {
            placement: Placement.BottomRight,
            enableArrow: false,
            backgroundBlurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
            aboutToDisappear: () => { if (this.activeMenuVideoId === item.videoId) this.activeMenuVideoId = ''; }
          })
        .onClick(() => { this.activeMenuVideoId = item.videoId; })
      }
      .width('100%').alignItems(VerticalAlign.Center)

      MediaThumb({
        imageUrl: item.thumbnailUrl || '',
        placeholderColor: ThumbnailPlaceholder.pickColor(item.videoId || item.title, 0),
        thumbId: 'sub_dyn_' + item.videoId,
        fillParent: true,
        useAspectRatio: true,
        borderRadiusVp: 10,
        showLive: false,
        isLive: false,
        durationText: item.durationText || ''
      })

      Text(item.title).fontSize(15).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.yourtube_text_primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        .lineHeight(21).width('100%')
    }
    .width('100%').padding(12).borderRadius(14).backgroundColor($r('app.color.yourtube_bg_surface'))
    .clickEffect(customAnimationUtil.isClickEffect(this.uiConfig))
    .onClick(() => { this.actionHub.openVideo(SubscriptionFeedStore.toVideoItem(item)); })
  }

  @Builder
  private RightFeedStream() {
    Refresh({ refreshing: $$this.isRefreshing }) {
      if (this.filteredItems.length === 0) {
        Column({ space: 12 }) {
          Text(this.subscriptions.length === 0
            ? '暂无订阅频道，点击左下角“管理”同步云端订阅'
            : (this.isRefreshing ? '正在加载频道视频...' : '暂无最新视频动态，下拉刷新试试'))
            .fontSize(13).fontColor($r('app.color.yourtube_text_secondary'))
            .textAlign(TextAlign.Center).padding({ left: 20, right: 20 })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
      } else {
        List({ space: 12, scroller: SubscriptionScrollCoordinator.scroller }) {
          ForEach(this.filteredItems, (item: SubscriptionFeedItem) => {
            ListItem() { this.DynamicCard(item) }
          }, (item: SubscriptionFeedItem) => this.selectedChannelId + '_' + item.videoId)

          if (this.selectedChannelId !== '' && (this.isLoadingMore || this.channelNextToken)) {
            ListItem() {
              Row() {
                Text(this.isLoadingMore ? '正在加载更多历史视频...' : '上拉加载更多')
                  .fontSize(12).fontColor($r('app.color.yourtube_text_secondary'))
              }.width('100%').height(44).justifyContent(FlexAlign.Center)
            }
          }
        }
        .width('100%').height('100%').padding({ left: 10, right: 10, top: 8, bottom: 16 })
        .scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
        .onReachEnd(() => {
          if (this.selectedChannelId !== '' && this.channelNextToken && !this.isLoadingMore) {
            this.loadChannelAllVideos(this.selectedChannelId, false);
          }
        })
      }
    }
    .layoutWeight(1).height('100%').pullToRefresh(true).refreshOffset(64)
    .onRefreshing(() => { this.refreshFeed(true); })
  }

  build() {
    Column() {
      Row().width('100%').height(this.safeAreaTop + TITLE_BAR_HEIGHT)
      Row() {
        this.LeftChannelRail()
        this.RightFeedStream()
      }.layoutWeight(1).width('100%')
    }
    .width('100%').height('100%').backgroundColor($r('app.color.yourtube_bg_page'))
    .padding({ bottom: this.safeAreaBottom })
    .bindSheet($$this.showManageSheet, this.ManageSheetBuilder(), {
      detents: [SheetSize.LARGE], dragBar: true, backgroundColor: $r('sys.color.background_secondary'), showClose: false
    })
  }
}

@Component
struct ChannelRailItem {
  @Prop channel: SearchChannelItem;
  @Prop isSelected: boolean = false;
  @Prop themePrimary: string = '#E53935';
  onSelect: () => void = () => {};

  build() {
    Column({ space: 5 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.channel.avatarUrl && this.channel.avatarUrl.length > 0) {
          Image(this.channel.avatarUrl)
            .width(44)
            .height(44)
            .objectFit(ImageFit.Cover)
            .borderRadius(22)
            .clip(true)
            .backgroundColor(this.channel.thumbnailColor || $r('app.color.yourtube_icon_hint'))
        } else {
          Circle({ width: 44, height: 44 })
            .fill(this.channel.thumbnailColor || $r('app.color.yourtube_icon_hint'))
        }
      }
      .width(48).height(48).borderRadius(24)
      .border({ width: this.isSelected ? 2 : 0, color: this.themePrimary })

      Text(this.channel.name || this.channel.channelId)
        .fontSize(11)
        .fontWeight(this.isSelected ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.isSelected ? this.themePrimary : $r('app.color.yourtube_text_secondary'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.Center).width('100%')
    }
    .width('100%').padding({ left: 4, right: 4 })
    .onClick(() => { this.onSelect(); })
  }
}