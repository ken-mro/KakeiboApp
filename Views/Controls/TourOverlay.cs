using KakeiboApp.Services;
using Microsoft.Maui.Controls.Shapes;

namespace KakeiboApp.Views.Controls;

public enum TourChoice { Next, Back, Skip }

/// <summary>
/// Dims the page except one rounded hole around the part being explained and the tab bar, and shows a bubble
/// with the explanation, スキップ, 戻る and 次へ in a fixed place above the tab bar, or at the top of the screen for a
/// part too tall to fit above it (<see cref="TourLayout"/>).
/// Laid over a page's root Grid by <see cref="Services.GuideService"/>. When its size changes while a step is shown
/// (an iPhone Duo opened or closed, a window resized), it raises <see cref="Resized"/> so the step is laid out again.
/// </summary>
public class TourOverlay : Grid, IDrawable
{
    readonly GraphicsView _dim = new();
    readonly Border _bubble;
    readonly Label _counter = new() { FontSize = 12, VerticalOptions = LayoutOptions.Center };
    readonly Border _sample;
    readonly Label _title = new() { FontFamily = "ZenMaruBold", FontSize = 18 };
    readonly Label _body = new() { FontSize = 15, LineBreakMode = LineBreakMode.WordWrap };
    readonly Button _next = new();
    readonly Button _back;
    readonly Button _skip;
    Rect _hole;
    Rect _dimmed;
    TaskCompletionSource<TourChoice>? _choice;
    IReadOnlyList<(string Title, string Body)> _texts = [];
    double _bubbleHeight;
    bool _aboveAddButton;
    Size _laidOutFor;
    // How far the window reaches past the overlay's left and right edges (the safe area beside the iPhone Duo's
    // vertical bar, or beside the Dynamic Island in landscape). The dim covers it too; top and bottom stay as they are.
    Thickness _outside;

    /// <summary>The overlay's size changed while a step is shown: lay the step out again and call <see cref="Place"/>.</summary>
    public event EventHandler? Resized;

    public TourOverlay()
    {
        _dim.Drawable = this;
        _dim.BackgroundColor = Colors.Transparent;
        AutomationProperties.SetIsInAccessibleTree(_dim, false);
        // Swallow taps on the dimmed page so nothing underneath runs during the tour.
        _dim.GestureRecognizers.Add(new TapGestureRecognizer());

        _counter.SetDynamicResource(Label.TextColorProperty, "InkMuted");
        _title.SetDynamicResource(Label.TextColorProperty, "Ink");
        _body.SetDynamicResource(Label.TextColorProperty, "Ink");
        SemanticProperties.SetHeadingLevel(_title, SemanticHeadingLevel.Level1);

        _skip = new Button { Text = "スキップ", Style = (Style)Application.Current!.Resources["TextButton"], HorizontalOptions = LayoutOptions.Start };
        SemanticProperties.SetHint(_skip, "使い方を閉じます");
        _skip.Clicked += (_, _) => _choice?.TrySetResult(TourChoice.Skip);
        _next.HeightRequest = -1;
        _next.MinimumHeightRequest = 48;
        _next.Padding = new Thickness(24, 0);
        _next.HorizontalOptions = LayoutOptions.End;
        _next.Clicked += (_, _) => _choice?.TrySetResult(TourChoice.Next);

        // 戻る: back to the previous page of the tour, which may be on another tab.
        _back = new Button { Text = "戻る", Style = (Style)Application.Current!.Resources["SmallOutlineButton"], MinimumHeightRequest = 48 };
        SemanticProperties.SetHint(_back, "前の説明に戻ります");
        _back.Clicked += (_, _) => _choice?.TrySetResult(TourChoice.Back);

        var buttons = new Grid { ColumnDefinitions = [new(GridLength.Star), new(GridLength.Auto), new(GridLength.Auto)], ColumnSpacing = 8 };
        buttons.Add(_skip, 0);
        buttons.Add(_back, 1);
        buttons.Add(_next, 2);

        _bubble = new Border
        {
            Padding = new Thickness(20, 16, 16, 12),
            StrokeShape = new RoundRectangle { CornerRadius = 24 },
            VerticalOptions = LayoutOptions.Start,
            Margin = new Thickness(TourLayout.Margin, 0),
            Shadow = new Shadow { Brush = new SolidColorBrush(ThemeTokens.Get("ShadowLavender")), Opacity = 0.3f, Radius = 24, Offset = new Point(0, 8) },
        };
        // The buttons stay at the bottom when a short text leaves the bubble taller than it needs.
        var content = new Grid { RowSpacing = 8, RowDefinitions = [new(GridLength.Auto), new(GridLength.Auto), new(GridLength.Auto), new(GridLength.Star), new(GridLength.Auto)] };
        // 「見本」: the amounts on the page are TourSample's, not the user's.
        var sampleText = new Label { Text = TourSample.Notice, FontFamily = "ZenMaruBold", FontSize = 12, VerticalOptions = LayoutOptions.Center };
        sampleText.SetDynamicResource(Label.TextColorProperty, "AccentInk");
        _sample = new Border
        {
            Padding = new Thickness(10, 3),
            StrokeThickness = 0,
            StrokeShape = new RoundRectangle { CornerRadius = 12 },
            Content = sampleText,
            HorizontalOptions = LayoutOptions.End,
        };
        _sample.SetDynamicResource(BackgroundColorProperty, "AccentSoft");
        var header = new Grid { ColumnDefinitions = [new(GridLength.Star), new(GridLength.Auto)], ColumnSpacing = 8 };
        header.Add(_counter, 0);
        header.Add(_sample, 1);
        content.Add(header, 0, 0);
        content.Add(_title, 0, 1);
        content.Add(_body, 0, 2);
        content.Add(buttons, 0, 4);
        _bubble.Content = content;
        _bubble.SetDynamicResource(BackgroundColorProperty, "Surface");

        Children.Add(_dim);
        Children.Add(_bubble);
        SizeChanged += OnSizeChanged;
    }

    void OnSizeChanged(object? sender, EventArgs e)
    {
        if (Width <= 0 || Height <= 0 || new Size(Width, Height) == _laidOutFor) return;
        // The texts wrap differently at another width.
        _bubbleHeight = 0;
        if (_choice is null) return;
        // Until the step is laid out again, dim the whole page rather than outline where the part used to be.
        _hole = Rect.Zero;
        _dimmed = TourLayout.Dimmed(new Size(Width, Height));
        _dim.Invalidate();
        Resized?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>
    /// Every text the tour may show. The bubble is made as tall as the longest one, so its top edge stays in the
    /// same place on every step too.
    /// </summary>
    public void Prepare(IEnumerable<(string Title, string Body)> texts)
    {
        _texts = texts.ToList();
        _bubbleHeight = 0;
    }

    double MeasureBubble(string counter, string next)
    {
        // A step may be on screen (laid out again after a resize): put its texts back afterwards.
        var shown = (_counter.Text, _next.Text, _title.Text, _body.Text, _back.IsVisible, _sample.IsVisible, _bubble.HeightRequest);
        _bubble.HeightRequest = -1;
        _counter.Text = counter;
        _next.Text = next;
        _back.IsVisible = true;
        _sample.IsVisible = true;
        var height = 0d;
        foreach (var (title, body) in _texts)
        {
            _title.Text = title;
            _body.Text = body;
            // Measure the bubble alone (its Margin is horizontal only).
            height = Math.Max(height, _bubble.Measure(Width, double.PositiveInfinity).Height);
        }
        (_counter.Text, _next.Text, _title.Text, _body.Text, _back.IsVisible, _sample.IsVisible, _bubble.HeightRequest) = shown;
        return height;
    }

    static string Counter(string guideName, int index, int count) => $"{guideName}　{index + 1} / {count}";

    /// <summary>The bubble's height, the same on every step of the tour (see <see cref="Prepare"/>).</summary>
    public double BubbleHeight(string guideName, int count, string lastButton)
    {
        if (_bubbleHeight <= 0) _bubbleHeight = MeasureBubble(Counter(guideName, count - 1, count), lastButton);
        return _bubbleHeight;
    }

    /// <summary>
    /// Shows one step and waits for 次へ, 戻る or スキップ. <paramref name="target"/> is empty when nothing is highlighted.
    /// <paramref name="bubbleAtTop"/> puts the bubble at the top of the screen, for a part moved below it.
    /// </summary>
    public Task<TourChoice> ShowAsync(Rect target, int index, int count, string guideName, string lastButton, string title, string body, bool showsSample, bool aboveAddButton, bool bubbleAtTop = false)
    {
        var counter = Counter(guideName, index, count);
        BubbleHeight(guideName, count, lastButton);
        _counter.Text = counter;
        _sample.IsVisible = showsSample;
        _title.Text = title;
        _body.Text = body;
        _next.Text = index == count - 1 ? lastButton : "次へ";
        _back.IsVisible = index > 0;
        _aboveAddButton = aboveAddButton;

        Place(target, bubbleAtTop);
        Opacity = 1;
        InputTransparent = false;

        SemanticScreenReader.Default.Announce($"{_counter.Text}。{(showsSample ? TourSample.Notice + "。" : string.Empty)}{title}。{body}");
        _choice = new TaskCompletionSource<TourChoice>();
        return _choice.Task;
    }

    /// <summary>
    /// Puts the bubble and the outline for the shown step at the overlay's current size. Before a step is shown
    /// <see cref="BubbleHeight"/> must have been measured at this size (GuideService does it to place the step).
    /// </summary>
    public void Place(Rect target, bool bubbleAtTop)
    {
        var screen = new Size(Width, Height);
        _laidOutFor = screen;
        // Fixed height, placed with TranslationY. Measured without the height it was given at the last size.
        _bubble.HeightRequest = -1;
        var bubbleHeight = Math.Max(_bubbleHeight, _bubble.Measure(Width, double.PositiveInfinity).Height);
        _bubble.HeightRequest = bubbleHeight;
        _bubble.TranslationY = bubbleAtTop ? TourLayout.TopBubbleTop : TourLayout.BubbleTop(screen, bubbleHeight, _aboveAddButton);
        _dimmed = TourLayout.Dimmed(screen);
        _hole = target.Width > 0 && target.Height > 0 ? TourLayout.Highlight(target, screen) : Rect.Zero;
        _outside = Outside();
        _dim.Margin = new Thickness(-_outside.Left, 0, -_outside.Right, 0);
        _dim.Invalidate();
    }

    /// <summary>How far the window reaches past the overlay's left and right edges.</summary>
    Thickness Outside()
    {
#if IOS || MACCATALYST
        if (Handler?.PlatformView is UIKit.UIView view && view.Window is UIKit.UIWindow window)
        {
            var r = view.ConvertRectToView(view.Bounds, window);
            return new Thickness(Math.Max(0, r.X), 0, Math.Max(0, window.Bounds.Width - r.Right), 0);
        }
#endif
        return default;
    }

    /// <summary>Hides the overlay while the next step's screen opens, so the old bubble cannot be tapped.</summary>
    public void Hide()
    {
        // Opacity rather than IsVisible, so the overlay keeps its size and position for measuring the next target.
        Opacity = 0;
        InputTransparent = true;
        _choice = null;
    }

    public void Draw(ICanvas canvas, RectF dirtyRect)
    {
        // The dim view reaches _outside past the overlay's sides, so the overlay's coordinates are moved by that much.
        var dx = (float)_outside.Left;
        var hole = _hole.Width > 0 && _hole.Height > 0
            ? new RectF((float)_hole.X + dx, (float)_hole.Y, (float)_hole.Width, (float)_hole.Height)
            : RectF.Zero;
        var path = new PathF();
        path.AppendRectangle(new RectF(0, 0, (float)(_dimmed.Width + _outside.Left + _outside.Right), (float)_dimmed.Height));
        if (!hole.IsEmpty) path.AppendRoundedRectangle(hole, 20);
        canvas.FillColor = ThemeTokens.Get("TourScrim");
        canvas.FillPath(path, WindingMode.EvenOdd);
        if (hole.IsEmpty) return;

        canvas.StrokeColor = ThemeTokens.Get("Accent");
        canvas.StrokeSize = 3;
        canvas.DrawRoundedRectangle(hole, 20);
    }
}
