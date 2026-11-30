import type {
  ButtonHTMLAttributes,
  HTMLAttributes,
  InputHTMLAttributes,
  LabelHTMLAttributes,
  Ref,
} from 'react';

type ClassProps = { className?: string };

function classes(...values: Array<string | false | undefined>) {
  return values.filter(Boolean).join(' ');
}

export function Button({
  className,
  variant = 'default',
  size = 'default',
  ...props
}: ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: 'default' | 'outline' | 'destructive' | 'inverse';
  size?: 'default' | 'sm';
}) {
  return (
    <button
      className={classes(
        'inline-flex min-h-10 items-center justify-center rounded-lg px-4 py-2 font-medium text-sm transition disabled:pointer-events-none disabled:opacity-50',
        variant === 'default' &&
          'bg-primary text-primary-foreground hover:opacity-90',
        variant === 'outline' && 'border border-input bg-background text-foreground hover:bg-muted',
        variant === 'destructive' && 'bg-destructive text-white hover:bg-destructive/90',
        variant === 'inverse' &&
          'border border-brand-white/40 bg-transparent text-brand-white hover:bg-brand-white/10 hover:text-brand-white',
        size === 'sm' && 'min-h-8 rounded-md px-3 text-xs',
        className
      )}
      {...props}
    />
  );
}

export function Input({
  className,
  ref,
  ...props
}: InputHTMLAttributes<HTMLInputElement> & { ref?: Ref<HTMLInputElement> }) {
  return (
    <input
      ref={ref}
      className={classes(
        'flex min-h-10 w-full rounded-lg border border-input bg-background px-3 py-2 text-sm shadow-sm outline-none transition placeholder:text-muted-foreground focus-visible:ring-2 focus-visible:ring-ring disabled:cursor-not-allowed disabled:opacity-50',
        className
      )}
      {...props}
    />
  );
}

export function Label({
  className,
  ...props
}: LabelHTMLAttributes<HTMLLabelElement>) {
  return (
    <label
      className={classes('font-medium text-sm leading-none', className)}
      {...props}
    />
  );
}

export function Card({ className, ...props }: HTMLAttributes<HTMLDivElement>) {
  return (
    <div
      className={classes(
        'rounded-2xl border border-border bg-card text-card-foreground shadow-sm',
        className
      )}
      {...props}
    />
  );
}

export function CardHeader({
  className,
  ...props
}: HTMLAttributes<HTMLDivElement>) {
  return (
    <div className={classes('flex flex-col gap-1.5 p-6', className)} {...props} />
  );
}

export function CardTitle({
  className,
  ...props
}: HTMLAttributes<HTMLHeadingElement>) {
  return (
    <h2 className={classes('font-semibold text-xl leading-none tracking-tight', className)} {...props} />
  );
}

export function CardDescription({
  className,
  ...props
}: HTMLAttributes<HTMLParagraphElement>) {
  return (
    <p className={classes('text-muted-foreground text-sm', className)} {...props} />
  );
}

export function CardContent({
  className,
  ...props
}: HTMLAttributes<HTMLDivElement>) {
  return <div className={classes('p-6 pt-0', className)} {...props} />;
}

export function Alert({
  className,
  variant,
  ...props
}: HTMLAttributes<HTMLDivElement> & { variant?: 'default' | 'destructive' }) {
  return (
    <div
      role="status"
      className={classes(
        'rounded-xl border border-border bg-card p-4 text-sm text-card-foreground',
        variant === 'destructive' && 'border-destructive/40 bg-destructive/5 text-destructive',
        className
      )}
      {...props}
    />
  );
}

export function AlertDescription({
  className,
  ...props
}: HTMLAttributes<HTMLParagraphElement>) {
  return <p className={className} {...props} />;
}

export function Badge({
  className,
  variant,
  ...props
}: HTMLAttributes<HTMLSpanElement> &
  ClassProps & { variant?: 'default' | 'secondary' | 'outline' }) {
  return (
    <span
      className={classes(
        'inline-flex items-center rounded-full border border-border px-2.5 py-0.5 font-medium text-xs',
        variant === 'secondary' && 'bg-secondary text-secondary-foreground',
        variant === 'outline' && 'bg-transparent',
        className
      )}
      {...props}
    />
  );
}
